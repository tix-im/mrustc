# rustc-chain series workflow: run the one-frontier child as sequential
# subgraphs until chain-state.json says the requested target is packaged.
#
# Each child retains the development contract in frontier.nix: one prepared
# Nix devshell, one persistent mutable compile/fix loop, then one immutable
# package import. The parent only sequences checkpoints and never compiles.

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
  chainRegistry = import ../../chain-versions.nix;

  # One round per committed frontier plus one spare round for a researcher
  # extending the registry to the next stable release during the first child.
  roundCount = builtins.length chainRegistry.chain + 1;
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

  mkAdvance =
    n:
    mkSubgraphFixtureStep {
      name = advanceName n;
      description = "Run one persistent-development frontier child (series round ${toString n} of ${toString roundCount}).";
      source = {
        type = "fixture";
        path = builtins.toString frontierWorkflow;
      };
      arguments = childArguments;
      stream-logs = true;
      propagate-outputs = false;
      child-timeout-secs = 90000;
      timeout-secs = 90000;
    };

  mkCheck =
    n:
    (mkScriptFixtureStep {
      name = checkName n;
      description = "Read chain-state.json after series round ${toString n} and route to completion or the next frontier.";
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

        if [ "$CODE" = 0 ] && [ -n "$TARGET" ] && [ "$STATUS" = built ]; then
          echo "CHAIN_TARGET_REACHED target=$TARGET round=${toString n}"
          exit 0
        fi
        if [ "$CODE" = 3 ]; then
          FRONTIER=$(jq -r '."last-exit"."packaged-version" // empty' "$STATE")
          echo "CHAIN_CHECKPOINT_READY frontier=$FRONTIER round=${toString n}"
          exit 0
        fi

        echo "series-check: invalid child outcome code=$CODE target=$TARGET status=$STATUS" >&2
        jq . "$STATE" >&2
        exit 4
      '';
    })
    // {
      env = commonEnv;
      timeout-secs = 300;
    };

  complete =
    (mkScriptFixtureStep {
      name = "complete";
      description = "Verify and publish the final chained toolchain result.";
      packages = [
        pkgs.jq
        pkgs.coreutils
      ];
      script = ''
        set -eu
        STATE="''${DESIGN_DIR:?DESIGN_DIR is required}/chain-state.json"
        TARGET=$(jq -r '."target-version" // empty' "$STATE")
        CODE=$(jq -r '."last-exit".code // "none"' "$STATE")
        STATUS=$(jq -r --arg target "$TARGET" '.stages[$target].status // empty' "$STATE")
        ROOT="$DESIGN_DIR/gcroots/rustc-$TARGET"

        if [ "$CODE" != 0 ] || [ -z "$TARGET" ] || [ "$STATUS" != built ] || [ ! -e "$ROOT" ]; then
          echo "series-complete: target verification failed" >&2
          jq . "$STATE" >&2
          exit 4
        fi

        OUT=$(readlink -f "$ROOT")
        mkdir -p "$TIX_OUT_RESULT"
        jq -n \
          --arg target "$TARGET" \
          --arg out "$OUT" \
          --arg report "$DESIGN_DIR/final-report.md" \
          '{status:"target-reached", "target-version":$target,
            "out-path":$out, report:$report}' \
          > "$TIX_OUT_RESULT/result.json"
        cat "$TIX_OUT_RESULT/result.json"
        echo "CHAIN_SERIES_COMPLETE target=$TARGET"
      '';
      outputs = [
        {
          name = "result";
          kind = "json";
          path = "result.json";
          required = true;
          description = "Final chained rustc target and immutable store path.";
        }
      ];
    })
    // {
      env = commonEnv;
      timeout-secs = 300;
    };

  exhausted =
    (mkScriptFixtureStep {
      name = "exhausted";
      description = "Fail when all generated frontier rounds checkpoint without reaching the requested target.";
      packages = [
        pkgs.jq
        pkgs.coreutils
      ];
      script = ''
        set -eu
        echo "rustc-chain: exhausted ${toString roundCount} frontier rounds before reaching the target" >&2
        if [ -s "$DESIGN_DIR/chain-state.json" ]; then
          jq . "$DESIGN_DIR/chain-state.json" >&2
        fi
        exit 4
      '';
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
          description = "frontier child completed successfully";
        };
      }
      {
        from = checkName n;
        to = "complete";
        condition = {
          script = ''exit_code == 0 && stdout.contains("CHAIN_TARGET_REACHED")'';
          description = "requested target is packaged";
        };
      }
      {
        from = checkName n;
        to = if n < roundCount then advanceName (n + 1) else "exhausted";
        condition = {
          script = ''exit_code == 0 && stdout.contains("CHAIN_CHECKPOINT_READY")'';
          description = "one frontier is checkpointed; advance the next child";
        };
      }
    ]
  ) roundNumbers;
in
mkWorkflowFixture {
  name = "rustc-chain";
  description = "Advance chained rustc frontiers as sequential child workflows until the requested target is packaged.";

  arguments = workflowArguments;
  validate-args = ''
    fn validate(args, ctx) {
      if args["feature-branch"] == "" {
        throw "feature-branch must not be empty";
      }
      return true;
    }
  '';

  steps = roundSteps // {
    inherit complete exhausted;
  };
  edges = roundEdges;
  default-timeout-secs = 90000;
}
