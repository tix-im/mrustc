# rustc-chain entry workflow: run the direct mrustc ascent child as a subgraph
# and publish its proven stage0 environment.
#
# The child owns one prepared Nix devshell, one persistent mutable compile/fix
# loop against the requested Rust source, then one immutable package import.
# The parent only verifies and publishes that result.

{
  pkgs,
  lib ? pkgs.lib,
  vxMeta ? null,
  mkScriptFixtureStep,
  mkAgentFixtureStep,
  mkFlakeFixtureStep,
  mkSubgraphFixtureStep,
  mkWorkflowFixture,
  driverFlakeRef,
  workerDevshellRef,
  stage0Smoke,
}:

let
  frontierWorkflow = import ./frontier.nix {
    inherit
      pkgs
      lib
      vxMeta
      mkScriptFixtureStep
      mkAgentFixtureStep
      mkFlakeFixtureStep
      mkWorkflowFixture
      driverFlakeRef
      workerDevshellRef
      ;
  };

  workflowArguments = frontierWorkflow.meta.arguments;
  # Each round is one child run: one coding turn plus its gates. A turn that
  # ends without a proof is the normal case for a hard compiler gap, not a
  # reason to end the run — its work is committed and the worktree, object
  # tree and extracted sources persist, so the next round resumes from there.
  roundCount = 8;
  roundNumbers = lib.range 1 roundCount;
  roundLabel = n: if n < 10 then "0${toString n}" else toString n;
  advanceName = n: "advance-${roundLabel n}";
  checkName = n: "check-${roundLabel n}";

  commonEnv = {
    SOURCE_REPO = "{{ args['source-repo'] }}";
    VX_META_REPO = "{{ args['vx-meta-repo'] }}";
    FEATURE_BRANCH = "{{ args['feature-branch'] }}";
    BASE_REF = "{{ args['base-ref'] }}";
    DESIGN_DIR = "{{ args['design-dir'] }}";
    TARGET_VERSION = "{{ args['target-version'] }}";
  };

  # A single-expression template preserves non-string values such as the
  # harness-model objects used by researcher/fixer.
  childArguments = lib.listToAttrs (
    map (argument: {
      name = argument.name;
      value = "\${args[\"${argument.name}\"]}";
    }) workflowArguments
  );

  # Implementation models, rotated one per round; this overrides the `fixer`
  # argument for the coding worker. A single model that is saturated upstream
  # otherwise stalls every round of a run. Indexed modulo the list length, so
  # any number of models fills the rounds.
  implementorsArgument = {
    name = "implementors";
    type = "list";
    description = "Implementation models as `<harness>#<model>`, rotated one per development round. Repeat the flag once per model.";
    required = false;
    default = [
      "opencode#gpt-5.5"
      "opencode#gpt-5.5-terra"
    ];
    constraints = {
      item-type = "harness-model";
      max-length = 8;
    };
  };
  roundChildArguments =
    n:
    childArguments
    // {
      fixer = "\${args[\"implementors\"][${toString (n - 1)} % args[\"implementors\"].len()]}";
    };

  # A round that ends without a packaged target is an expected outcome, so
  # every round but the last reports its non-zero exits as step success and
  # lets the edges route on the raw code. A step the engine considers FAILED
  # stops the run outright and its outgoing edges never fire, which is what
  # made the first four-round attempt terminate after round one.
  retryExitCodes = [
    1
    2
    3
    4
    5
  ];

  mkAdvance =
    n:
    mkSubgraphFixtureStep {
      name = advanceName n;
      description = "Run the persistent direct-mrustc ascent child.";
      source = {
        type = "fixture";
        path = builtins.toString frontierWorkflow;
      };
      arguments = roundChildArguments n;
      stream-logs = true;
      propagate-outputs = false;
      child-timeout-secs = 90000;
      timeout-secs = 90000;
    }
    // lib.optionalAttrs (n < roundCount) { success-exit-codes = retryExitCodes; };

  # Spacing between rounds, so a burst of launch attempts does not all land in
  # the same upstream-capacity window. Short by default: this only needs to
  # break up retry bursts, and once workers are running the wait is dead time.
  # Raise CHAIN_ROUND_COOLDOWN_SECS when the provider is refusing launches.
  # Holds no lease, so a waiting round never blocks anything.
  mkCooldown =
    n:
    (mkScriptFixtureStep {
      name = "cooldown-${roundLabel n}";
      description = "Wait before the next development round so retries do not all land in one overloaded window.";
      packages = [ pkgs.coreutils ];
      script = ''
        set -eu
        SECS="''${CHAIN_ROUND_COOLDOWN_SECS:-60}"
        echo "cooldown: waiting ''${SECS}s before the next development round"
        sleep "$SECS"
        echo "COOLDOWN_DONE"
      '';
    })
    // {
      timeout-secs = 1800;
    };

  mkCheck =
    n:
    (mkScriptFixtureStep {
      name = checkName n;
      description = "Verify the direct target result written by the child.";
      packages = [
        pkgs.jq
        pkgs.coreutils
      ];
      script = ''
        set -eu
        STATE="''${DESIGN_DIR:?DESIGN_DIR is required}/chain-state.json"
        if [ ! -s "$STATE" ]; then
          echo "series-check: missing chain-state.json" >&2
          exit 4
        fi

        CODE=$(jq -r '."last-exit".code // "none"' "$STATE")
        TARGET=$(jq -r '."target-version" // empty' "$STATE")
        STATUS=$(jq -r --arg target "$TARGET" '.stages[$target].status // empty' "$STATE")

        MODE=$(jq -r '.mode // empty' "$STATE")
        if [ "$CODE" = 0 ] && [ "$MODE" = direct-mrustc ] && \
          [ -n "$TARGET" ] && [ "$STATUS" = built ]; then
          echo "DIRECT_TARGET_REACHED target=$TARGET"
          exit 0
        fi

        echo "direct-target-check: invalid child outcome code=$CODE target=$TARGET status=$STATUS mode=$MODE" >&2
        jq . "$STATE" >&2
        exit 4
      '';
    })
    // {
      env = commonEnv;
      timeout-secs = 300;
    }
    // lib.optionalAttrs (n < roundCount) { success-exit-codes = retryExitCodes; };

  complete =
    (mkScriptFixtureStep {
      name = "complete";
      description = "Verify and publish the direct mrustc stage0 result.";
      packages = [
        pkgs.jq
        pkgs.coreutils
        stage0Smoke
      ];
      script = ''
        set -eu
        STATE="''${DESIGN_DIR:?DESIGN_DIR is required}/chain-state.json"
        TARGET=$(jq -r '."target-version" // empty' "$STATE")
        CODE=$(jq -r '."last-exit".code // "none"' "$STATE")
        STATUS=$(jq -r --arg target "$TARGET" '.stages[$target].status // empty' "$STATE")
        SMOKE=$(jq -r --arg target "$TARGET" '.stages[$target]["compile-smoke"] // empty' "$STATE")
        MODE=$(jq -r '.mode // empty' "$STATE")
        SAMPLE=$(jq -r --arg target "$TARGET" '.stages[$target]["smoke-sample"] // empty' "$STATE")
        ROOT="$DESIGN_DIR/gcroots/mrustc-stage0-$TARGET"

        if [ "$CODE" != 0 ] || [ -z "$TARGET" ] || [ "$STATUS" != built ] || \
          [ "$MODE" != direct-mrustc ] || [ "$SMOKE" != passed ] || \
          [ ! -f "$SAMPLE" ] || [ ! -e "$ROOT" ]; then
          echo "direct-complete: target verification failed" >&2
          jq . "$STATE" >&2
          exit 4
        fi

        OUT=$(readlink -f "$ROOT")
        STAGE0="$OUT/output-$TARGET"
        RUSTC_VERSION=$(mrustc-stage0-smoke "$STAGE0" "$TARGET" "$SAMPLE")
        mkdir -p "$TIX_OUT_RESULT"
        jq -n \
          --arg target "$TARGET" \
          --arg out "$OUT" \
          --arg rustcVersion "$RUSTC_VERSION" \
          --arg report "$DESIGN_DIR/final-report.md" \
          '{status:"target-reached", mode:"direct-mrustc",
            "target-version":$target, "out-path":$out,
            "rustc-version":$rustcVersion,
            "compile-smoke":"passed", report:$report}' \
          > "$TIX_OUT_RESULT/result.json"
        cat "$TIX_OUT_RESULT/result.json"
        echo "DIRECT_ASCENT_COMPLETE target=$TARGET"
      '';
      outputs = [
        {
          name = "result";
          kind = "json";
          path = "result.json";
          required = true;
          description = "Direct mrustc stage0 target and immutable store path.";
        }
      ];
    })
    // {
      env = commonEnv;
      timeout-secs = 300;
    };

  roundSteps = lib.foldl' lib.recursiveUpdate { } (
    map (
      n:
      {
        "${advanceName n}" = mkAdvance n;
        "${checkName n}" = mkCheck n;
      }
      // lib.optionalAttrs (n < roundCount) { "cooldown-${roundLabel n}" = mkCooldown n; }
    ) roundNumbers
  );

  roundEdges = lib.concatMap (
    n:
    [
      {
        from = advanceName n;
        to = checkName n;
        condition = {
          script = "exit_code == 0";
          description = "direct-ascent child completed successfully";
        };
      }
      {
        from = checkName n;
        to = "complete";
        condition = {
          script = ''exit_code == 0 && stdout.contains("DIRECT_TARGET_REACHED")'';
          description = "requested direct target is packaged";
        };
      }
    ]
    ++ lib.optionals (n < roundCount) [
      {
        from = advanceName n;
        to = "cooldown-${roundLabel n}";
        condition = {
          script = "exit_code != 0";
          description = "child ended without a packaged target; back off before retrying";
        };
      }
      {
        from = checkName n;
        to = "cooldown-${roundLabel n}";
        condition = {
          script = "exit_code != 0";
          description = "target not yet proven; back off before retrying";
        };
      }
      {
        from = "cooldown-${roundLabel n}";
        to = advanceName (n + 1);
        condition = {
          script = "exit_code == 0";
          description = "resume development from the persistent worktree";
        };
      }
    ]
  ) roundNumbers;
in
mkWorkflowFixture {
  name = "rustc-chain";
  description = "Develop mrustc directly against the requested Rust release in one persistent child workflow, then package its stage0.";

  arguments = workflowArguments ++ [ implementorsArgument ];
  validate-args = ''
    fn validate(args, ctx) {
      if args["feature-branch"] == "" {
        throw "feature-branch must not be empty";
      }
      return true;
    }
  '';

  steps = roundSteps // { inherit complete; };
  edges = roundEdges;
  default-timeout-secs = 90000;
}
