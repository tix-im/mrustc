# rustc-chain child: develop mrustc directly against one requested Rust source
# in a persistent worktree/devshell, then package the proven stage0 once.
#
# Shape:
#
#   prepare ──ASCENT_NEEDED──> design-ascent ──> develop-target
#      └──────ASCENT_READY────────────────────────^
#   develop-target ──> development-gate ──> review-target ──> review-gate
#     ──> package-target ──> write-report ──> finalize-chain
#
# Tix prepares the Nix devshell once and the manager spawns the requested ACP
# coding worker inside it. The worker iterates in mrustc's ignored object,
# source, and output trees until the requested direct stage0 passes. Only then
# may the deterministic packager issue one small Nix import.

{
  pkgs,
  lib ? pkgs.lib,
  vxMeta ? null,
  mkScriptFixtureStep,
  mkAgentFixtureStep,
  mkFlakeFixtureStep,
  mkWorkflowFixture,
  # "<flake-src>#rustc-chain-driver" — static self-ref the host flake step
  # builds and runs; the dynamic per-stage refs are computed INSIDE it.
  driverFlakeRef,
  # Dev shell containing dependencies + rustc-chain-dev, prepared host-side
  # once before the coding worker is spawned.
  workerDevshellRef,
}:

let
  hasVxMeta = vxMeta != null;

  prepare = mkScriptFixtureStep {
    name = "prepare";
    description = "Validate the repo/branch/registry, stamp run-id + budget anchor, adopt-or-allocate the vx-meta change unit, and decide whether the registry needs extending.";
    packages = [
      pkgs.git
      pkgs.jq
      pkgs.coreutils
      pkgs.gnugrep
    ]
    ++ lib.optionals hasVxMeta [ vxMeta ];
    script = ''
      set -eu
      SOURCE="''${SOURCE_REPO:?SOURCE_REPO is required}"
      BRANCH="''${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
      BASE="''${BASE_REF:-nix}"
      TARGET="''${TARGET_VERSION:-}"
      META_REPO="''${VX_META_REPO:-$SOURCE}"
      FLOW_ID="''${TIX_WORKFLOW_RUN_ID:-unknown-run}"

      if [ ! -e "$SOURCE/.git" ]; then
        echo "prepare: ERROR source repo is not a git repository: $SOURCE" >&2
        exit 2
      fi
      cd "$SOURCE"
      git config --global --add safe.directory "$SOURCE" 2>/dev/null || true
      if ! git config user.name >/dev/null; then git config user.name "rustc-chain"; fi
      if ! git config user.email >/dev/null; then git config user.email "rustc-chain@tixim.local"; fi

      # Branch ref only — the operator's checked-out HEAD is never touched.
      if ! git rev-parse --verify --quiet "$BRANCH" >/dev/null; then
        if ! git rev-parse --verify --quiet "$BASE" >/dev/null; then
          echo "prepare: ERROR base ref '$BASE' not found" >&2
          exit 2
        fi
        git branch -f "$BRANCH" "$BASE"
        echo "prepare: created branch ref $BRANCH at $BASE"
      fi

      # The mutable compiler build belongs to the feature branch's linked
      # worktree. Reuse an existing checkout or create one stable checkout;
      # never switch the operator's main worktree.
      WORKTREE=$(git worktree list --porcelain | awk -v wanted="refs/heads/$BRANCH" '
        /^worktree / { path = substr($0, 10) }
        /^branch / && substr($0, 8) == wanted { print path; exit }
      ')
      if [ -z "$WORKTREE" ]; then
        SLUG=$(printf '%s' "$BRANCH" | tr -c 'A-Za-z0-9._-' '-')
        WORKTREE="$SOURCE/.worktrees/tix-$SLUG"
        if [ -e "$WORKTREE" ]; then
          echo "prepare: ERROR reserved worktree path already exists: $WORKTREE" >&2
          exit 2
        fi
        git worktree add "$WORKTREE" "$BRANCH"
        echo "prepare: created persistent feature worktree"
      fi

      # Keep the run scratch out of every commit via the local exclude.
      GITDIR="$(git rev-parse --git-common-dir 2>/dev/null || echo .git)"
      case "$GITDIR" in /*) : ;; *) GITDIR="$SOURCE/$GITDIR" ;; esac
      mkdir -p "$GITDIR/info"
      if ! grep -qxF '.tix/' "$GITDIR/info/exclude" 2>/dev/null; then
        printf '%s\n' '.tix/' >> "$GITDIR/info/exclude"
      fi

      mkdir -p "$DESIGN_DIR"
      # The design directory is branch-scoped and intentionally survives
      # resubmission. Preserve compiler objects, extracted sources, logs, and
      # notes. Schema 3 separates direct mrustc ascent from the older official
      # compiler-chain state so an old packaged tip cannot satisfy this flow.
      STATE="$DESIGN_DIR/chain-state.json"
      if [ -s "$STATE" ] && [ "$(jq -r '.schema // 0' "$STATE")" != 3 ]; then
        cp "$STATE" "$DESIGN_DIR/pre-direct-chain-state.json"
        printf '{"schema":3,"mode":"direct-mrustc","stages":{}}\n' > "$STATE"
      elif [ -s "$STATE" ]; then
        TMP=$(mktemp)
        jq '
          del(.["last-exit"])
          | .schema = 3
          | .mode = "direct-mrustc"
          | .stages = ((.stages // {}) | with_entries(
              if (.value.status == "building" or .value.status == "packaging")
              then .value.status = "interrupted"
              else .
              end
            ))
        ' "$STATE" > "$TMP"
        mv "$TMP" "$STATE"
      else
        printf '{"schema":3,"mode":"direct-mrustc","stages":{}}\n' > "$STATE"
      fi
      rm -f "$DESIGN_DIR/stage-report.md" "$DESIGN_DIR/final-report.md" \
        "$DESIGN_DIR/dev-plan.json" "$DESIGN_DIR/dev-proof.json" \
        "$DESIGN_DIR/review-report.json" "$DESIGN_DIR/review-report.md"
      printf '%s' "$WORKTREE" > "$DESIGN_DIR/worktree-path"

      # Role briefs on disk. The dispatch manager is asked to forward its whole
      # step prompt into workers.spawn; under load it has spawned workers with
      # an empty task description instead, which wastes the entire round. A
      # worker that reads its brief from a file cannot be handed nothing.
      mkdir -p "$DESIGN_DIR/roles"
      cp ${./instructions/researcher.md} "$DESIGN_DIR/roles/researcher.md"
      cp ${./instructions/developer.md} "$DESIGN_DIR/roles/developer.md"
      cp ${./instructions/reviewer.md} "$DESIGN_DIR/roles/reviewer.md"
      chmod u+w "$DESIGN_DIR/roles/"*.md
      write_export() {
        printf 'export %s=' "$1"
        jq -nr --arg value "$2" '$value | @sh'
      }
      {
        write_export SOURCE_REPO "$SOURCE"
        write_export FEATURE_BRANCH "$BRANCH"
        write_export DESIGN_DIR "$DESIGN_DIR"
        write_export TARGET_VERSION "$TARGET"
        write_export CHAIN_WORKTREE "$WORKTREE"
        if [ -n "''${TIX_PROJECT_CACHE_DIR:-}" ]; then
          write_export TIX_PROJECT_CACHE_DIR "$TIX_PROJECT_CACHE_DIR"
          write_export CARGO_HOME "''${CARGO_HOME:-$TIX_PROJECT_CACHE_DIR/cargo-home}"
          write_export SCCACHE_DIR "''${SCCACHE_DIR:-$TIX_PROJECT_CACHE_DIR/sccache}"
          write_export SCCACHE_CACHE_SIZE "''${SCCACHE_CACHE_SIZE:-50G}"
        fi
        printf '%s\n' 'cd -- "$CHAIN_WORKTREE"'
      } > "$DESIGN_DIR/dev-env.sh"

      # Real workflow run id for every flow-id downstream (agents cannot read
      # env; they read this file). Budget anchor is per-RUN: driver rounds
      # inherit earlier rounds' burn through it.
      printf '%s' "$FLOW_ID" > "$DESIGN_DIR/run-id"
      date +%s > "$DESIGN_DIR/run-started-at"

      if ! git cat-file -e "$BRANCH:chain-versions.nix" 2>/dev/null; then
        echo "prepare: ERROR chain-versions.nix is not committed on '$BRANCH'" >&2
        exit 2
      fi

      # vx-meta unit: adopt the branch's non-terminal change or allocate one.
      # The chain is ONE long-lived change across many runs — recovery is the
      # default, not a mode. Everything here is best-effort: metadata must
      # never block the build chain.
      if command -v vx-meta >/dev/null 2>&1 && [ -e "$META_REPO/.git" ]; then
        (cd "$META_REPO" && vx-meta --format json init >/dev/null 2>&1) || true
        LIST=$( (cd "$META_REPO" && vx-meta --format json list --type changes 2>/dev/null) || echo '[]')
        CID=$(printf '%s' "$LIST" | jq -r --arg b "$BRANCH" \
          '[.[]? | select(.title == $b and .state != "done" and .state != "dead")] | sort_by(.updated_at) | reverse | (first // empty) | .id' \
          2>/dev/null || true)
        if [ -z "$CID" ] || [ "$CID" = "null" ]; then
          NEW=$( (cd "$META_REPO" && vx-meta --format json item new changes \
            --title "$BRANCH" --repo-branch "$BRANCH" --field "target_branch=$BRANCH") 2>/dev/null || echo '{}')
          CID=$(printf '%s' "$NEW" | jq -r '.id // empty')
          if [ -n "$CID" ]; then
            WORK=$(mktemp -d)
            (cd "$META_REPO" && vx-meta --format json item checkout changes "$CID" --dest "$WORK" >/dev/null 2>&1) || true
            {
              echo "# $BRANCH — direct mrustc ascent"
              echo
              echo "Driven by the rustc-chain workflow. Target registry:"
              echo "chain-versions.nix; compatibility notes: Notes/ChainAscent.md;"
              echo "per-run state: chain-state.json in the run's design folder."
            } > "$WORK/design.md"
            (cd "$META_REPO" && vx-meta --format json item commit changes "$CID" \
              -m "rustc-chain: seed design" --from "$WORK" >/dev/null 2>&1) || true
            rm -rf "$WORK"
            echo "prepare: allocated changes/$CID"
          fi
        else
          echo "prepare: adopted changes/$CID"
        fi
        if [ -n "''${CID:-}" ] && [ "$CID" != "null" ]; then
          printf '%s' "$CID" > "$DESIGN_DIR/change-id"
          (cd "$META_REPO" && vx-meta --format json item log-flow changes "$CID" \
            --flow-id "$FLOW_ID" --workflow rustc-chain --phase started >/dev/null 2>&1) || true
          # Walk toward `working`, tolerating whatever state the unit is in
          # (pending/designed/working/blocked): illegal hops just no-op.
          for to in designed working; do
            (cd "$META_REPO" && vx-meta --format json item transition changes "$CID" \
              --to "$to" --flow-id "$FLOW_ID" >/dev/null 2>&1) || true
          done
          ST=$( (cd "$META_REPO" && vx-meta --format json item get changes "$CID" 2>/dev/null) | jq -r '.state // "unknown"' 2>/dev/null || echo unknown)
          jq -n --arg id "$CID" --arg b "$BRANCH" --arg s "$ST" --arg f "$FLOW_ID" \
            '{id:$id, type:"changes", state:$s, repo_branch:$b, flow_id:$f}' \
            > "$DESIGN_DIR/change.json"
          echo "prepare: change unit changes/$CID state=$ST"
        else
          : > "$DESIGN_DIR/change-id"
          echo "prepare: WARNING vx-meta allocation failed; continuing untracked" >&2
        fi
      else
        : > "$DESIGN_DIR/change-id"
        echo "prepare: vx-meta not wired into this run (degraded mode)"
      fi

      # A committed registry entry is sufficient to run the deterministic
      # driver. The researcher is needed only to extend the registry for an
      # explicitly requested target that is not present yet.
      NEED_ASCENT=0
      if [ -n "$TARGET" ]; then
        if ! git show "$BRANCH:chain-versions.nix" | grep -qF "version = \"$TARGET\""; then
          NEED_ASCENT=1
          echo "prepare: target $TARGET not yet in the committed registry"
        fi
      fi
      if [ "$NEED_ASCENT" = 1 ]; then
        echo "ASCENT_NEEDED branch=$BRANCH target=''${TARGET:-registry-tip}"
      else
        echo "ASCENT_READY branch=$BRANCH target=''${TARGET:-registry-tip}"
      fi
    '';
  };

  design-ascent = mkAgentFixtureStep {
    name = "design-ascent";
    description = "Dispatch a researcher ACP worker to extend the committed ascent registry.";
    instructions = ./instructions/researcher.md;
    packages = [ pkgs.coreutils ];
    working-dir = "{{ args['source-repo'] }}";
  };

  developerInstructions = ''
    Runtime bootstrap is explicit because Tix worker sandboxes do not inherit
    the parent step environment. Before EVERY shell command, run:

      source "{{ args['design-dir'] }}/dev-env.sh"
      cd "$CHAIN_WORKTREE"

    The source repository is `{{ args['source-repo'] }}`, the feature branch is
    `{{ args['feature-branch'] }}`, the target is
    `{{ args['target-version'] }}`, and the linked worktree path is recorded in
    that environment file. Starting in the source repository's main checkout
    is expected; do not treat it as a blocker and do not edit that checkout.

    ${builtins.readFile ./instructions/developer.md}
  '';

  develop-frontier = mkAgentFixtureStep {
    name = "develop-frontier";
    description = "Dispatch the coding worker inside one prepared Nix devshell; iterate until mrustc directly compiles the requested stage0.";
    instructions = developerInstructions;
    packages = [ pkgs.coreutils ];
    working-dir = "{{ args['source-repo'] }}";
  };

  development-gate = mkScriptFixtureStep {
    name = "development-gate";
    description = "Fail closed unless development produced a clean, current, direct-mrustc proof and the expected target artifacts.";
    packages = [
      pkgs.git
      pkgs.jq
      pkgs.coreutils
    ];
    script = ''
      set -eu
      SOURCE="''${SOURCE_REPO:?SOURCE_REPO is required}"
      BRANCH="''${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
      TARGET="''${TARGET_VERSION:?TARGET_VERSION is required}"
      PROOF="$DESIGN_DIR/dev-proof.json"

      if [ ! -s "$PROOF" ]; then
        echo "development-gate: coding worker did not produce dev-proof.json" >&2
        exit 5
      fi

      HEAD=$(git -C "$SOURCE" rev-parse "$BRANCH^{commit}")
      WORKTREE=$(jq -r '.worktree // empty' "$PROOF")
      if [ -z "$WORKTREE" ] || [ ! -e "$WORKTREE/.git" ]; then
        echo "development-gate: proof does not identify a valid linked worktree" >&2
        exit 5
      fi
      if [ "$(git -C "$WORKTREE" rev-parse HEAD)" != "$HEAD" ] ||
        [ "$(git -C "$WORKTREE" symbolic-ref --quiet --short HEAD || true)" != "$BRANCH" ]; then
        echo "development-gate: proof worktree is not the requested branch head" >&2
        exit 5
      fi
      if [ -n "$(git -C "$WORKTREE" status --porcelain --untracked-files=normal)" ]; then
        echo "development-gate: linked worktree is not clean" >&2
        git -C "$WORKTREE" status --short >&2
        exit 5
      fi

      jq -e \
        --arg target "$TARGET" \
        --arg head "$HEAD" \
        --arg worktree "$WORKTREE" \
        '
          .schema == 2
          and .status == "passed"
          and .mode == "direct-mrustc"
          and .version == $target
          and ."target-version" == $target
          and ."branch-commit" == $head
          and ."compile-smoke" == "passed"
          and ."stage0-hello-smoke" == "passed"
          and .worktree == $worktree
          and ."stage0-dir" == ($worktree + "/output-" + $target)
          and ((."smoke-sample" // "") | startswith($worktree + "/"))
          and ((."rustc-version" // "") | length > 0)
        ' "$PROOF" >/dev/null || {
          echo "development-gate: proof does not satisfy the direct target contract" >&2
          exit 5
        }

      STAGE0=$(jq -r '."stage0-dir"' "$PROOF")
      SAMPLE=$(jq -r '."smoke-sample"' "$PROOF")
      HELLO="$WORKTREE/run_rustc/output-$TARGET/prefix-s/bin/hello_world"
      for executable in "$STAGE0/rustc" "$STAGE0/cargo" "$HELLO"; do
        if [ ! -x "$executable" ]; then
          echo "development-gate: proven executable is missing: $executable" >&2
          exit 5
        fi
      done
      if [ ! -f "$SAMPLE" ]; then
        echo "development-gate: proven smoke sample is missing: $SAMPLE" >&2
        exit 5
      fi

      echo "DIRECT_DEVELOPMENT_PROVED target=$TARGET commit=$HEAD"
    '';
  };

  reviewerInstructions = ''
    Runtime bootstrap is explicit because Tix worker sandboxes do not inherit
    the parent step environment. Before EVERY shell command, run:

      source "{{ args['design-dir'] }}/dev-env.sh"
      cd "$CHAIN_WORKTREE"

    The source repository is `{{ args['source-repo'] }}`, the feature branch is
    `{{ args['feature-branch'] }}`, the target is
    `{{ args['target-version'] }}`, and the linked worktree path is recorded in
    that environment file. Starting in the source repository's main checkout
    is expected; do not treat it as a blocker and do not edit that checkout.

    ${builtins.readFile ./instructions/reviewer.md}
  '';

  review-frontier = mkAgentFixtureStep {
    name = "review-frontier";
    description = "Dispatch an independent Opus review and repair pass over the direct-mrustc stage0 and its committed proof.";
    instructions = reviewerInstructions;
    packages = [ pkgs.coreutils ];
    working-dir = "{{ args['source-repo'] }}";
  };

  review-gate = mkScriptFixtureStep {
    name = "review-gate";
    description = "Fail closed unless review approved the current clean commit and the target derivation has no predecessor-rustc chain.";
    packages = [
      pkgs.git
      pkgs.jq
      pkgs.nix
      pkgs.coreutils
      pkgs.gnugrep
    ];
    script = ''
      set -eu
      SOURCE="''${SOURCE_REPO:?SOURCE_REPO is required}"
      BRANCH="''${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
      TARGET="''${TARGET_VERSION:?TARGET_VERSION is required}"
      REVIEW="$DESIGN_DIR/review-report.json"
      PROOF="$DESIGN_DIR/dev-proof.json"

      if [ ! -s "$REVIEW" ] || [ ! -s "$PROOF" ]; then
        echo "review-gate: missing review or direct-build proof" >&2
        exit 5
      fi

      WORKTREE=$(jq -r '.worktree // empty' "$PROOF")
      if [ -z "$WORKTREE" ] || [ ! -e "$WORKTREE/.git" ]; then
        echo "review-gate: proof does not identify a valid linked worktree" >&2
        exit 5
      fi
      if [ -n "$(git -C "$WORKTREE" status --porcelain --untracked-files=normal)" ]; then
        echo "review-gate: linked worktree is not clean" >&2
        git -C "$WORKTREE" status --short >&2
        exit 5
      fi

      HEAD=$(git -C "$SOURCE" rev-parse "$BRANCH^{commit}")
      PROOF_COMMIT=$(jq -r '."branch-commit" // empty' "$PROOF")
      REVIEW_COMMIT=$(jq -r '."reviewed-commit" // empty' "$REVIEW")
      jq -e \
        --arg target "$TARGET" \
        --arg head "$HEAD" \
        --arg proofCommit "$PROOF_COMMIT" \
        '
          .schema == 1
          and .verdict == "approved"
          and ."target-version" == $target
          and ."reviewed-commit" == $head
          and ."proof-commit" == $proofCommit
          and .checks."direct-mrustc" == true
          and .checks."no-predecessor-rustc" == true
          and .checks."exact-target-alias" == true
          and .checks."compiler-proof" == true
          and .checks."worktree-clean" == true
        ' "$REVIEW" >/dev/null
      if [ "$PROOF_COMMIT" != "$HEAD" ] || [ "$REVIEW_COMMIT" != "$HEAD" ]; then
        echo "review-gate: proof or review is stale relative to branch head" >&2
        exit 5
      fi

      ALIAS=$(printf '%s' "$TARGET" | tr . _)
      REF="git+file://$SOURCE?ref=$BRANCH"
      PNAME=$(nix --extra-experimental-features "nix-command flakes" eval \
        --raw "$REF#packages.x86_64-linux.$ALIAS.pname")
      if [ "$PNAME" != "mrustc-bootstrap-$TARGET" ]; then
        echo "review-gate: $ALIAS resolves to '$PNAME', not direct mrustc bootstrap" >&2
        exit 5
      fi
      for ATTR in latest default; do
        PNAME=$(nix --extra-experimental-features "nix-command flakes" eval \
          --raw "$REF#packages.x86_64-linux.$ATTR.pname")
        case "$PNAME" in
          mrustc-bootstrap-*) ;;
          *)
            echo "review-gate: $ATTR resolves to '$PNAME', not a direct mrustc bootstrap" >&2
            exit 5
            ;;
        esac
      done

      DRV=$(nix --extra-experimental-features "nix-command flakes" eval \
        --raw "$REF#packages.x86_64-linux.$ALIAS.drvPath")
      GRAPH=$(mktemp)
      trap 'rm -f "$GRAPH"' EXIT
      nix --extra-experimental-features "nix-command flakes" derivation show \
        --recursive "$DRV" > "$GRAPH"
      if jq -er '
        .derivations
        | to_entries[]
        | .value.name // ""
        | select(
            test("^rustc-[0-9.]+-chained-[0-9.]+$")
            or test("^rustc-1[.]90[.]0-toolchain-")
          )
      ' "$GRAPH" >/dev/null; then
        echo "review-gate: target derivation depends on a predecessor rustc chain" >&2
        exit 5
      fi

      echo "DIRECT_REVIEW_APPROVED target=$TARGET commit=$HEAD"
    '';
  };

  package-frontier = mkFlakeFixtureStep {
    name = "package-frontier";
    description = "Import the branch-matched, development-proven direct stage0 into an immutable Nix package exactly once.";
    flake-ref = driverFlakeRef;
    runtime = "host";
  };

  write-report = mkScriptFixtureStep {
    name = "write-report";
    description = "Assemble final-report.md mechanically from chain-state.json and the stage/fix notes.";
    packages = [
      pkgs.jq
      pkgs.coreutils
    ];
    script = ''
      set -eu
      mkdir -p "$DESIGN_DIR"
      REPORT="$DESIGN_DIR/final-report.md"
      STATE="$DESIGN_DIR/chain-state.json"
      {
        echo "# rustc-chain report: ''${FEATURE_BRANCH:-?}"
        echo
        if [ -s "$STATE" ]; then
          code=$(jq -r '."last-exit".code // "none"' "$STATE")
          tgt=$(jq -r '."target-version" // "?"' "$STATE")
          case "$code" in
            0) echo "**Outcome: TARGET VERIFIED** — mrustc directly produced rustc $tgt and its packaged stage0 passed the smoke gates." ;;
            4) echo "**Outcome: PACKAGE FAILURE** — the one immutable build of stage $(jq -r '."last-exit"."failing-version" // "?"' "$STATE") failed after mutable development passed." ;;
            *) echo "**Outcome: INCOMPLETE** — no final driver exit recorded (the run died early)." ;;
          esac
          echo
          echo "## Stages"
          echo
          jq -r '.stages | to_entries[]
            | "- \(.key): \(.value.status // "?")"
              + (if .value["rustc-version"] then "; `\(.value["rustc-version"])`" else "" end)
              + (if .value["compile-smoke"] then "; compile smoke \(.value["compile-smoke"])" else "" end)' "$STATE"
        else
          echo "No chain-state.json was written — the run died before the driver started."
        fi
        for f in stage-report.md dev-notes.md review-report.md; do
          if [ -s "$DESIGN_DIR/$f" ]; then
            echo
            echo "## $f"
            echo
            cat "$DESIGN_DIR/$f"
          fi
        done
      } > "$REPORT"
      echo "REPORT_WRITTEN bytes=$(wc -c < "$REPORT")"
    '';
  };

  finalize-chain = mkScriptFixtureStep {
    name = "finalize-chain";
    description = "Sync the vx-meta unit with reality: commit run artifacts, transition from chain-state.json ground truth, mirror the actual state into change.json.";
    packages = [
      pkgs.git
      pkgs.jq
      pkgs.coreutils
    ]
    ++ lib.optionals hasVxMeta [ vxMeta ];
    script = ''
      set -eu
      SOURCE="''${SOURCE_REPO:?SOURCE_REPO is required}"
      cd "''${VX_META_REPO:-$SOURCE}"
      mkdir -p "$DESIGN_DIR"
      BRANCH="''${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
      FLOW_ID="''${TIX_WORKFLOW_RUN_ID:-unknown-run}"
      if [ -s "$DESIGN_DIR/run-id" ]; then FLOW_ID=$(cat "$DESIGN_DIR/run-id"); fi

      CID=""
      if [ -s "$DESIGN_DIR/change-id" ]; then CID=$(cat "$DESIGN_DIR/change-id"); fi
      if [ -z "$CID" ] || ! command -v vx-meta >/dev/null 2>&1; then
        echo "finalize-chain: no vx-meta change to sync (degraded mode or pre-allocation failure)"
        exit 0
      fi

      WORK=".vx-meta/work/changes/$CID"
      vx-meta --format json item checkout changes "$CID" --dest "$WORK" >/dev/null
      for a in final-report.md chain-state.json stage-report.md dev-notes.md review-report.md review-report.json; do
        if [ -f "$DESIGN_DIR/$a" ]; then cp "$DESIGN_DIR/$a" "$WORK/$a"; fi
      done
      vx-meta --format json item commit changes "$CID" -m "rustc-chain: run artifacts" --from "$WORK" >/dev/null 2>&1 || true

      # Transition strictly from ground truth. 0 = direct target reached;
      # 4 = immutable import failed; anything else died early.
      code=$(jq -r '."last-exit".code // "none"' "$DESIGN_DIR/chain-state.json" 2>/dev/null || echo none)
      PHASE=incomplete
      case "$code" in
        0)
          for to in for_review done; do
            vx-meta --format json item transition changes "$CID" --to "$to" --flow-id "$FLOW_ID" >/dev/null 2>&1 || true
          done
          PHASE=done
          ;;
        4)
          vx-meta --format json item transition changes "$CID" --to blocked --flow-id "$FLOW_ID" >/dev/null 2>&1 || true
          PHASE=blocked
          ;;
      esac
      vx-meta --format json item log-flow changes "$CID" \
        --flow-id "$FLOW_ID" --workflow rustc-chain --phase "$PHASE" >/dev/null 2>&1 || true

      ST=$( (vx-meta --format json item get changes "$CID" 2>/dev/null) | jq -r '.state // "unknown"' 2>/dev/null || echo unknown)
      jq -n --arg id "$CID" --arg b "$BRANCH" --arg s "$ST" --arg f "$FLOW_ID" \
        '{id:$id, type:"changes", state:$s, repo_branch:$b, flow_id:$f}' \
        > "$DESIGN_DIR/change.json"
      echo "CHAIN_FINALIZED change=$CID state=$ST phase=$PHASE"
    '';
  };

  # Rendered into every step that touches the repo/state.
  commonEnv = {
    SOURCE_REPO = "{{ args['source-repo'] }}";
    VX_META_REPO = "{{ args['vx-meta-repo'] }}";
    FEATURE_BRANCH = "{{ args['feature-branch'] }}";
    BASE_REF = "{{ args['base-ref'] }}";
    DESIGN_DIR = "{{ args['design-dir'] }}";
    TARGET_VERSION = "{{ args['target-version'] }}";
  };

  managerSystemPrompt = ''
    You are a dispatch-only workflow manager. You have no shell, file, search,
    or editing tools.

    The task brief for this step is ALWAYS on disk at
    `{{ env.DESIGN_DIR }}/roles/{{ env.CHAIN_WORKER_ROLE }}.md`. You do not
    need to read it and you must not require a user prompt to proceed: you
    always have a task, so never report that the step lacks a description,
    repository, specification, or acceptance criteria. If the step's user
    prompt is also present, forward it as well, but its absence changes
    nothing.

    Spawn one worker at a time, with at most three launch attempts. Each
    attempt uses:
    - name: `rustc-chain-{{ env.CHAIN_WORKER_ROLE }}-attempt-N`
    - harness: `{{ env.CHAIN_WORKER_HARNESS }}`
    - model: `{{ env.CHAIN_WORKER_MODEL }}`
    - cwd: `{{ env.SOURCE_REPO }}`
    - tool_profile: `full`
    - room_mode: `direct`
    - instructions: start with exactly this, then append the step's user
      prompt when there is one:
      `Read {{ env.DESIGN_DIR }}/roles/{{ env.CHAIN_WORKER_ROLE }}.md and follow it exactly. Repository: {{ env.SOURCE_REPO }}. Feature branch: {{ env.FEATURE_BRANCH }}. Target Rust release: {{ env.CHAIN_TARGET }}. Environment setup: source {{ env.DESIGN_DIR }}/dev-env.sh. Do not stop until that brief's success condition is met or you have a concrete blocker to report.`

    Never spawn a worker with an empty or summarised task description, and
    never finish this step without having spawned at least one worker.

    The agent definition has already prepared its worker devshell once. Do not
    override or disable it in `workers.spawn`. Wait with `workers.wait`; do not
    poll. A `Done` state means only that an ACP turn ended, not that the task
    succeeded. After every attention event, inspect `workers.status` and, when
    needed, `workers.tail`.

    A worker that ends its turn having done real work but without finishing
    the task — it hit a hard compiler bug, diagnosed it, and stopped — is NOT
    done. Continue that same live session with `workers.send`, quoting its own
    reported blocker and telling it to keep going from there: the worktree,
    object tree and build state are all still warm, whereas a fresh worker in
    the next round starts from nothing and re-derives what this one already
    learned. Allow up to six such continuation turns before giving up on the
    step. Only a passing proof, a terminal infrastructure failure, or that
    limit ends the step.

    If the worker is `errored` with a transient upstream or transport error,
    retry the same live session with `workers.send`; allow at most three such
    recovery turns. If a terminal `Done` message is only an overload, rate
    limit, transport failure, or an explicit statement that no work ran,
    dismiss it and launch the next attempt. Retry a failed launch only when its
    status identifies a transient or transport failure. Do not retry auth,
    fatal, compiler, test, or task failures as infrastructure failures.

    Report success only when the worker's final message clearly says the
    current task completed. Report failure after the bounded retries or any
    non-transient failure, then call `workflow.finish`. Downstream mechanical
    gates are authoritative and deliberately reject missing or stale
    artifacts. Use only `workers.spawn`, `workers.wait`, `workers.status`,
    `workers.tail`, `workers.send`, `workers.dismiss`, `workflow.report`, and
    `workflow.finish`.
  '';

  # One writer at a time per (repo, branch): the development worker mutates its
  # linked worktree and the packager reads the committed branch.
  chainLease = [
    {
      resource = "git:rustc-chain:{{ args['source-repo'] }}:{{ args['feature-branch'] }}";
      mode = "exclusive";
      auto-derive-conflicts = false;
      acquire-timeout-secs = 600;
    }
  ];

  mkWorkerDispatch =
    {
      base,
      role,
      modelArg,
      timeout,
    }:
    base
    // {
      agent = "chain-dispatch-manager";
      interactive = false;
      timeout-secs = timeout;
      hold-slot-on-suspend = true;
      leases = chainLease;
      env = commonEnv // {
        CHAIN_WORKER_ROLE = role;
        CHAIN_WORKER_HARNESS = ''{{ args["${modelArg}"].harness }}'';
        CHAIN_WORKER_MODEL = ''{{ args["${modelArg}"].model }}'';
        TIX_ACP_HARNESS = ''{{ args["${modelArg}"].harness }}'';
        TIX_ACP_OPENCODE_MODEL = ''{{ args["${modelArg}"].model }}'';
        CHAIN_TARGET = "{{ args['target-version'] }}";
      };
    };

  packageStep = package-frontier // {
    timeout-secs = 86400;
    success-exit-codes = [ 0 ];
    leases = chainLease;
    env = commonEnv;
  };
  # Every development turn must land at least one commit for the target
  # version. Without this, a turn that improves the compiler but does not yet
  # reach a full passing proof leaves its work dirty in the worktree: the
  # fail-closed development-gate then rejects it ("worktree is not clean"),
  # the next run starts from an unreviewable pile of uncommitted edits, and a
  # cancelled run can lose the work outright. Always-run so it also fires when
  # the coding worker's turn itself failed or timed out.
  devCommit =
    (mkScriptFixtureStep {
      name = "dev-commit";
      description = "Commit whatever the development turn produced on the feature branch, so each turn lands at least one target-version commit.";
      packages = [
        pkgs.git
        pkgs.coreutils
        pkgs.jq
      ];
      script = ''
        set -eu
        SOURCE="''${SOURCE_REPO:?SOURCE_REPO is required}"
        BRANCH="''${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
        TARGET="''${TARGET_VERSION:-unknown}"

        WORKTREE=""
        if [ -s "$DESIGN_DIR/worktree-path" ]; then
          WORKTREE=$(cat "$DESIGN_DIR/worktree-path")
        fi
        if [ -z "$WORKTREE" ] || [ ! -e "$WORKTREE/.git" ]; then
          echo "dev-commit: no development worktree recorded; nothing to commit" >&2
          echo "DEV_COMMIT_SKIPPED reason=no-worktree"
          exit 0
        fi

        # .tix/ is excluded via the repo's local git exclude, so run artifacts
        # never enter these commits.
        if [ -z "$(git -C "$WORKTREE" status --porcelain --untracked-files=normal)" ]; then
          echo "dev-commit: worktree already clean at $(git -C "$WORKTREE" rev-parse --short HEAD)"
          echo "DEV_COMMIT_CLEAN head=$(git -C "$WORKTREE" rev-parse HEAD)"
          exit 0
        fi

        FILES=$(git -C "$WORKTREE" status --porcelain --untracked-files=normal | wc -l | tr -d ' ')
        git -C "$WORKTREE" add -A
        git -C "$WORKTREE" commit -q -m "Advance direct mrustc support for Rust $TARGET

Development turn output ($FILES paths) committed by the rustc-chain
workflow so the turn's compiler work is durable and reviewable. See
\$DESIGN_DIR/dev-notes.md for the failure/diagnosis account."
        HEAD=$(git -C "$WORKTREE" rev-parse HEAD)
        echo "dev-commit: committed $FILES paths as $(git -C "$WORKTREE" rev-parse --short HEAD)"
        echo "DEV_COMMIT_CREATED head=$HEAD files=$FILES"
      '';
    })
    // {
      timeout-secs = 600;
      runtime = "host";
      always-run = true;
      leases = chainLease;
      env = commonEnv;
    };

in
mkWorkflowFixture {
  name = "rustc-chain-frontier";
  description = "Develop mrustc directly against one Rust target in a persistent Nix environment, then package the proven stage0.";

  arguments = [
    {
      name = "source-repo";
      type = "directory";
      description = "The mrustc repository (transparent rw mount). The coding worker uses the feature branch's linked worktree beneath this repository.";
      required = true;
      positional = true;
      mount = {
        mapping = "transparent";
        path-var = "SOURCE_REPO";
        access = "rw";
        options = {
          auto-parent-source = true;
        };
      };
    }
    {
      name = "vx-meta-repo";
      type = "directory";
      description = "Repository holding the vx-meta orphan branch. Defaults to the source repository.";
      required = false;
      default-template = "{{ args['source-repo'] }}";
      mount = {
        mapping = "transparent";
        path-var = "VX_META_REPO";
        access = "rw";
        options = {
          auto-parent-source = true;
        };
      };
    }
    {
      name = "feature-branch";
      type = "str";
      description = "Branch where mrustc compatibility fixes and target metadata are committed.";
      required = false;
      default = "rustc-chain";
    }
    {
      name = "base-ref";
      type = "str";
      description = "Base ref used when feature-branch does not exist yet.";
      required = false;
      default = "nix";
    }
    {
      name = "design-dir";
      type = "str";
      description = "Run scratch folder (chain-state.json, stage logs, gc roots, reports). Under the source repo, git-excluded.";
      required = false;
      default-template = "{{ args['source-repo'] }}/.tix/{{ args['feature-branch'] | slugify }}";
    }
    {
      name = "target-version";
      type = "str";
      description = "Rust source version mrustc must compile directly. Empty = the committed registry tip.";
      required = false;
      default = "";
    }
    {
      name = "single-model";
      type = "str";
      description = "One-model mode: `<harness>#<model>` used for researcher, fixer, and reviewer when they are not set explicitly. Empty = each role uses its own default.";
      required = false;
      default = "";
    }
    {
      name = "researcher";
      type = "harness-model";
      description = "Ascent designer as `<harness>#<model>` (strong model). Explicit value wins over single-model.";
      required = false;
      default-template = "{{ args['single-model'] if args['single-model'] else 'claude-code#opus' }}";
    }
    {
      name = "fixer";
      type = "harness-model";
      description = "Coding worker as `<harness>#<model>`. It owns the persistent compile/fix loop. Explicit value wins over single-model.";
      required = false;
      default-template = "{{ args['single-model'] if args['single-model'] else 'opencode#gpt-5.6-sol' }}";
    }
    {
      name = "reviewer";
      type = "harness-model";
      description = "Independent direct-bootstrap reviewer as `<harness>#<model>`. Explicit value wins over single-model.";
      required = false;
      default-template = "{{ args['single-model'] if args['single-model'] else 'claude-code#opus' }}";
    }
  ];

  validate-args = ''
    fn validate(args, ctx) {
      if args["feature-branch"] == "" {
        throw "feature-branch must not be empty";
      }
      return true;
    }
  '';

  agents = [
    {
      name = "chain-dispatch-manager";
      description = "Tool-only manager that spawns the requested ACP worker in the prebuilt chain devshell.";
      system-prompt = managerSystemPrompt;
      harness-orchestration-mode = "single";
      temperature = 0.0;
      suggested-models = [
        {
          model = "gpt-5.6-sol";
          temperature = 0.0;
          priority = 1;
        }
      ];
      allow-delegation = true;
      manage = true;
      tool-profile = "orchestrator";
      worker-devshell = workerDevshellRef;
      worker-workspace = "{{ args['source-repo'] }}";
      nix-daemon = true;
      network-mode = "bridge";
      max-iterations = 24;
      manager-tool-budget = {
        max-tool-calls-per-turn = 20;
        max-tool-calls-per-session = 64;
        max-repeated-tool-calls = 8;
      };
      tools = [
        "workers.spawn"
        "workers.status"
        "workers.tail"
        "workers.send"
        "workers.dismiss"
        "workers.wait"
        "workflow.report"
        "workflow.finish"
      ];
      tags = [
        "rustc-chain"
        "dispatch"
        "acp"
      ];
    }
  ];

  steps = {
    prepare = prepare // {
      timeout-secs = 600;
      env = commonEnv;
    };

    design-ascent = mkWorkerDispatch {
      base = design-ascent;
      role = "researcher";
      modelArg = "researcher";
      timeout = 7200;
    };

    develop-frontier = mkWorkerDispatch {
      base = develop-frontier;
      role = "developer";
      modelArg = "fixer";
      timeout = 82800;
    };

    dev-commit = devCommit;

    development-gate = development-gate // {
      timeout-secs = 300;
      runtime = "host";
      leases = chainLease;
      env = commonEnv;
    };

    review-frontier = mkWorkerDispatch {
      base = review-frontier;
      role = "reviewer";
      modelArg = "reviewer";
      timeout = 14400;
    };

    review-gate = review-gate // {
      timeout-secs = 1800;
      runtime = "host";
      leases = chainLease;
      env = commonEnv;
    };

    package-frontier = packageStep;

    write-report = write-report // {
      timeout-secs = 300;
      # Sync steps run regardless of how the chain ended (merged here — the
      # fixture builders drop unknown fields).
      always-run = true;
      env = commonEnv;
    };

    finalize-chain = finalize-chain // {
      timeout-secs = 600;
      always-run = true;
      env = commonEnv;
    };
  };

  edges = [
    {
      from = "prepare";
      to = "design-ascent";
      condition = {
        script = ''exit_code == 0 && stdout.contains("ASCENT_NEEDED")'';
        description = "requested target is beyond the committed registry";
      };
    }
    {
      from = "prepare";
      to = "develop-frontier";
      condition = {
        script = ''exit_code == 0 && stdout.contains("ASCENT_READY")'';
        description = "committed registry covers the target";
      };
    }
    {
      from = "design-ascent";
      to = "develop-frontier";
      condition = {
        script = "exit_code == 0";
        description = "ascent designed and committed";
      };
    }
    {
      from = "develop-frontier";
      to = "dev-commit";
      condition = {
        script = "true";
        description = "land the development turn's work (dev-commit is always-run)";
      };
    }
    {
      from = "dev-commit";
      to = "development-gate";
      condition = {
        script = "exit_code == 0";
        description = "development turn committed; check for a passing proof";
      };
    }
    {
      from = "development-gate";
      to = "review-frontier";
      condition = {
        script = ''exit_code == 0 && stdout.contains("DIRECT_DEVELOPMENT_PROVED")'';
        description = "clean branch-bound direct target proof exists";
      };
    }
    {
      from = "review-frontier";
      to = "review-gate";
      condition = {
        script = "exit_code == 0";
        description = "independent reviewer completed";
      };
    }
    {
      from = "review-gate";
      to = "package-frontier";
      condition = {
        script = "exit_code == 0";
        description = "review, proof, and direct-from-mrustc derivation graph agree";
      };
    }
    {
      from = "package-frontier";
      to = "write-report";
      condition = {
        script = "true";
        description = "report the single package attempt";
      };
    }
    {
      from = "write-report";
      to = "finalize-chain";
      condition = {
        script = "true";
        description = "sync vx-meta from ground truth";
      };
    }
  ];

  default-timeout-secs = 3600;
}
