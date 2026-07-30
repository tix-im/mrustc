#!/usr/bin/env bash
#
# Mutable development driver for a direct mrustc bootstrap target.
#
# Nix prepares this script's tool environment and verifies the release archive.
# All compiler development happens incrementally in the linked feature worktree.
# No official rustc predecessor is used. The immutable package import happens
# only after this driver has proved a clean branch commit.

set -euo pipefail

: "${SOURCE_REPO:?SOURCE_REPO is required}"
: "${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
: "${DESIGN_DIR:?DESIGN_DIR is required}"
: "${RUSTC_CHAIN_SCCACHE_WRAPPER:?RUSTC_CHAIN_SCCACHE_WRAPPER is required}"
: "${RUSTC_CHAIN_STAGE0_SMOKE:?RUSTC_CHAIN_STAGE0_SMOKE is required}"
TARGET_VERSION=${TARGET_VERSION:-}

NIXARGS=(--extra-experimental-features "nix-command flakes")
STATE="$DESIGN_DIR/chain-state.json"
PLAN="$DESIGN_DIR/dev-plan.json"
PROOF="$DESIGN_DIR/dev-proof.json"
DEV="$DESIGN_DIR/dev"
LOGS="$DESIGN_DIR/dev-logs"
CORES=${RUSTC_CHAIN_CORES:-${NIX_BUILD_CORES:-$(nproc)}}
MINICARGO_JOBS=${RUSTC_CHAIN_MINICARGO_JOBS:-1}
LLVM_JOBS=${RUSTC_CHAIN_LLVM_JOBS:-$CORES}

# sccache does not recognise mrustc's command-line interface. Keep it scoped
# to the C/C++ compilers configured below so Rust build-script probes can call
# mrustc directly.
unset CARGO_INCREMENTAL RUSTC_WRAPPER
if [ -z "${SCCACHE_DIR:-}" ]; then
  if [ -n "${TIX_PROJECT_CACHE_DIR:-}" ]; then
    SCCACHE_DIR="$TIX_PROJECT_CACHE_DIR/sccache"
  else
    SCCACHE_DIR="$DEV/cache/sccache"
  fi
fi
export SCCACHE_DIR
export SCCACHE_CACHE_SIZE="${SCCACHE_CACHE_SIZE:-50G}"
export LIBRARY_PATH="${RUSTC_CHAIN_RUNTIME_LIBRARY_PATH}${LIBRARY_PATH:+:$LIBRARY_PATH}"
mkdir -p "$SCCACHE_DIR"
if [ -z "${SCCACHE_SERVER_UDS:-}" ]; then
  SCCACHE_SERVER_UDS="${XDG_RUNTIME_DIR:-/tmp}/sccache-$(printf %s "$SCCACHE_DIR" | cksum | cut -d' ' -f1).sock"
fi
export SCCACHE_SERVER_UDS

mkdir -p "$DEV/home" "$DEV/tmp" "$LOGS" "$DESIGN_DIR/gcroots"
if [ ! -s "$STATE" ] || [ "$(jq -r '.schema // 0' "$STATE" 2>/dev/null || echo 0)" != 3 ]; then
  echo "mrustc-ascent-dev: state schema is not initialized; rerun the workflow prepare step" >&2
  exit 2
fi

state_patch() {
  local version=$1
  local patch=$2
  local tmp
  tmp=$(mktemp)
  jq --arg v "$version" --argjson p "$patch" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '.stages[$v] = ((.stages[$v] // {}) + $p)
     | .["updated-at"] = $at' \
    "$STATE" > "$tmp"
  mv "$tmp" "$STATE"
}

find_worktree() {
  if [ -s "$DESIGN_DIR/worktree-path" ]; then
    local recorded
    recorded=$(cat "$DESIGN_DIR/worktree-path")
    if [ -d "$recorded" ]; then
      printf '%s\n' "$recorded"
      return
    fi
  fi

  git -C "$SOURCE_REPO" worktree list --porcelain |
    awk -v wanted="refs/heads/$FEATURE_BRANCH" '
      /^worktree / { path = substr($0, 10) }
      /^branch / && substr($0, 8) == wanted { print path; exit }
    '
}

WORKTREE=$(find_worktree)
if [ -z "$WORKTREE" ] || [ ! -d "$WORKTREE" ]; then
  echo "mrustc-ascent-dev: feature branch worktree not found" >&2
  exit 2
fi

head_sha() {
  git -C "$WORKTREE" rev-parse HEAD
}

registry_json() {
  nix "${NIXARGS[@]}" eval --impure --json --expr "import $WORKTREE/chain-versions.nix"
}

target_entry() {
  local registry=$1
  jq -c --arg target "$TARGET_VERSION" \
    '.chain[] | select(.version == $target)' <<<"$registry"
}

target_minor() {
  printf '%s\n' "${1%.*}"
}

sample_relative_for() {
  case "$1" in
    1.97.*) printf '%s\n' "samples/no_core-1_97.rs" ;;
    1.9[0-6].*) printf '%s\n' "samples/no_core-1_90.rs" ;;
    *) printf '%s\n' "samples/no_core.rs" ;;
  esac
}

stage0_dir_for() {
  printf '%s/output-%s\n' "$WORKTREE" "$1"
}

hello_for() {
  printf '%s/run_rustc/output-%s/prefix-s/bin/hello_world\n' "$WORKTREE" "$1"
}

stage0_ok() {
  local version=$1
  local stage0 sample hello
  stage0=$(stage0_dir_for "$version")
  sample="$WORKTREE/$(sample_relative_for "$version")"
  hello=$(hello_for "$version")
  "$RUSTC_CHAIN_STAGE0_SMOKE" "$stage0" "$version" "$sample" >/dev/null 2>&1 &&
    [ -x "$hello" ] &&
    [ "$("$hello")" = "Hello, world!" ]
}

packaged_stage0_for() {
  local version=$1
  local link="$DESIGN_DIR/gcroots/mrustc-stage0-$version"
  local packaged_commit
  packaged_commit=$(jq -r --arg v "$version" \
    '.stages[$v]["resolved-at-commit"] // empty' "$STATE")
  if [ "$packaged_commit" = "$(head_sha)" ] && [ -e "$link" ]; then
    printf '%s\n' "$(readlink -f "$link")/output-$version"
  fi
}

write_plan() {
  local registry entry stage0 sample packaged=""
  registry=$(registry_json)
  if [ -z "$TARGET_VERSION" ]; then
    TARGET_VERSION=$(jq -r '.chain[-1].version // empty' <<<"$registry")
  fi
  entry=$(target_entry "$registry")
  if [ -z "$TARGET_VERSION" ] || [ -z "$entry" ]; then
    echo "mrustc-ascent-dev: target is absent from chain-versions.nix" >&2
    exit 2
  fi

  stage0=$(stage0_dir_for "$TARGET_VERSION")
  sample="$WORKTREE/$(sample_relative_for "$TARGET_VERSION")"
  packaged=$(packaged_stage0_for "$TARGET_VERSION")
  local development_ready=false target_packaged=false
  if stage0_ok "$TARGET_VERSION"; then
    development_ready=true
  fi
  if [ -n "$packaged" ] &&
    "$RUSTC_CHAIN_STAGE0_SMOKE" "$packaged" "$TARGET_VERSION" "$sample" >/dev/null 2>&1; then
    target_packaged=true
  fi

  jq -n \
    --arg target "$TARGET_VERSION" \
    --arg stage0 "$stage0" \
    --arg sample "$sample" \
    --arg worktree "$WORKTREE" \
    --arg commit "$(head_sha)" \
    --arg srcHash "$(jq -r '.srcHash' <<<"$entry")" \
    --arg mrustcTarget "$(target_minor "$TARGET_VERSION")" \
    --argjson developmentReady "$development_ready" \
    --argjson targetPackaged "$target_packaged" \
    '{
      schema: 2,
      mode: "direct-mrustc",
      "target-version": $target,
      "mrustc-target-version": $mrustcTarget,
      "stage0-dir": $stage0,
      "smoke-sample": $sample,
      "source-hash": $srcHash,
      "development-ready": $developmentReady,
      "target-packaged": $targetPackaged,
      worktree: $worktree,
      "branch-commit": $commit
    }' > "$PLAN"
  cat "$PLAN"
}

run_logged() {
  local log=$1
  shift
  set +e
  "$@" 2>&1 | tee -a "$log"
  local rc=${PIPESTATUS[0]}
  set -e
  return "$rc"
}

sccache_stats() {
  echo "mrustc-ascent-dev: sccache dir=$SCCACHE_DIR"
  echo "mrustc-ascent-dev: sccache basedirs=${SCCACHE_BASEDIRS:-none}"
  sccache --show-stats 2>/dev/null || true
}

begin_attempt() {
  local version=$1
  local attempts
  attempts=$(jq -r --arg v "$version" \
    '(.stages[$v]["dev-attempts"] // 0) + 1' "$STATE")
  state_patch "$version" "$(jq -n \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson attempts "$attempts" \
    '{status:"building", mode:"direct-mrustc",
      "dev-attempts":$attempts, "dev-attempt-started-at":$at}')"
}

# How far this attempt got through the target's crate graph, against the best
# any attempt has reached. A run that is behind its own high-water mark is
# carrying a regression, and that has to be found before anything is layered
# on top of it — the brief says so, but the failure report is what actually
# gets read.
frontier_report() {
  local log=$1
  local now best best_commit
  now=$(grep -oE '[0-9]+c/[0-9]+t\)' "$log" 2>/dev/null | tail -200 |
    sed -E 's#([0-9]+)c/.*#\1#' | sort -n | tail -1)
  [ -n "$now" ] || now=0

  # High-water mark and the commit that reached it, carried in chain-state so
  # a later attempt has something concrete to diff against rather than a bare
  # number.
  best=$(jq -r '."best-frontier" // 0' "$STATE" 2>/dev/null || echo 0)
  best_commit=$(jq -r '."best-frontier-commit" // ""' "$STATE" 2>/dev/null || echo "")
  if [ "$now" -gt "$best" ] 2>/dev/null; then
    best=$now
    best_commit=$(head_sha)
    state_top "$(jq -n --argjson f "$best" --arg c "$best_commit" \
      '{"best-frontier":$f, "best-frontier-commit":$c}')" 2>/dev/null || true
  fi

  if [ "$now" -ge "$best" ] 2>/dev/null; then
    state_top '{"attempts-behind":0}' 2>/dev/null || true
  fi
  echo "- crates built this attempt: $now"
  echo "- best ever reached: $best${best_commit:+ (at commit \`$best_commit\`)}"
  if [ "$best" -gt "$now" ] 2>/dev/null; then
    echo "- **REGRESSION: this attempt is $((best - now)) crates behind the high-water mark.**"
    if [ -n "$best_commit" ]; then
      echo "  Diff the compiler against that commit —"
      echo "  \`git diff $best_commit..HEAD -- src/\` — and fix or revert what"
      echo "  cost the ground before adding new workarounds."
      local behind_since
      behind_since=$(jq -r '."attempts-behind" // 0' "$STATE" 2>/dev/null || echo 0)
      behind_since=$((behind_since + 1))
      state_top "$(jq -n --argjson n "$behind_since" '{"attempts-behind":$n}')" 2>/dev/null || true
      if [ "$behind_since" -ge 10 ] 2>/dev/null; then
        echo "  This is attempt $behind_since below the mark. Individual fixes are"
        echo "  not recovering it, so stop adding them: restore the compiler to"
        echo "  that commit wholesale with"
        echo "  \`git checkout $best_commit -- src/ && git commit\`, confirm the"
        echo "  frontier returns, then re-approach the original blocker from"
        echo "  there one change at a time."
      fi
    else
      echo "  Find the change that caused it with \`git log\`/\`git diff\` on the"
      echo "  feature branch and fix or revert it before adding new workarounds."
    fi
  fi
}

record_failure() {
  local version=$1
  local phase=$2
  local log=$3
  local attempts
  attempts=$(jq -r --arg v "$version" \
    '.stages[$v]["dev-attempts"] // 0' "$STATE")
  {
    echo "# Direct mrustc bootstrap failure: rustc $version"
    echo
    echo "- phase: \`$phase\`"
    echo "- branch commit: \`$(head_sha)\`"
    echo "- mutable build log: \`$log\`"
    echo "- development attempt: $attempts"
    frontier_report "$log"
    echo
    echo "## Log tail"
    echo
    echo '```'
    tail -n 200 "$log" 2>/dev/null || true
    echo '```'
  } > "$DESIGN_DIR/stage-report.md"
  state_patch "$version" "$(jq -n --arg phase "$phase" --arg log "$log" \
    --argjson attempts "$attempts" \
    '{status:"development-failed", mode:"direct-mrustc", phase:$phase,
      "dev-attempts":$attempts, "log-tail-path":$log}')"
  rm -f "$PROOF"
  echo "mrustc-ascent-dev: $phase failed for $version" >&2
  return 4
}

prefetch_source() {
  local version=$1
  local hash=$2
  local url="https://static.rust-lang.org/dist/rustc-$version-src.tar.gz"
  nix "${NIXARGS[@]}" store prefetch-file --json --expected-hash "$hash" "$url" |
    jq -r '.storePath'
}

prepare_rustc_source() {
  local version=$1
  local archive=$2
  local src_dir="rustc-$version-src"
  local patch_file="$src_dir.patch"
  local patch_stamp="$src_dir/.mrustc-patch-sha256"
  local current_hash previous_hash=""

  current_hash=$(sha256sum "$patch_file" | awk '{print $1}')
  if [ -s "$patch_stamp" ]; then
    previous_hash=$(cat "$patch_stamp")
  fi

  if [ "$current_hash" != "$previous_hash" ]; then
    echo "mrustc-ascent-dev: refreshing rustc $version source for updated bootstrap patch"
    # Restore release files while retaining generated directories, including
    # the expensive LLVM build nested below the extracted source tree.
    tar -xzf "$archive"
    patch -d "$src_dir" -p0 -i "../$patch_file"
    printf '%s\n' "$current_hash" > "$patch_stamp"
  fi

  touch "$src_dir/extracted" "$src_dir/dl-version"
}

direct_build_commands() {
  local version=$1
  local hash=$2
  local minor stage0 sample archive hello base_cxx cached_cxx
  minor=$(target_minor "$version")
  stage0=$(stage0_dir_for "$version")
  sample="$WORKTREE/$(sample_relative_for "$version")"
  hello=$(hello_for "$version")

  cd "$WORKTREE" || return $?
  export HOME="$DEV/home"
  export TMPDIR="$DEV/tmp"
  export RUSTC_VERSION="$version"
  export MRUSTC_TARGET_VER="$minor"
  export OUTDIR_SUF="-$version"
  export PARLEVEL="$MINICARGO_JOBS"
  export LLVM_PARLEVEL="$LLVM_JOBS"
  export MRUSTC_CCACHE=1
  base_cxx=${RUSTC_CHAIN_CXX:-c++}
  cached_cxx="$RUSTC_CHAIN_SCCACHE_WRAPPER $base_cxx"
  export CXX="$base_cxx"
  export LLVM_CMAKE_OPTS_EXTRA="CMAKE_C_COMPILER_LAUNCHER=$RUSTC_CHAIN_SCCACHE_WRAPPER CMAKE_CXX_COMPILER_LAUNCHER=$RUSTC_CHAIN_SCCACHE_WRAPPER"
  mkdir -p "$HOME" "$TMPDIR" || return $?

  archive=$(prefetch_source "$version" "$hash") || return $?
  if [ ! -e "rustc-$version-src.tar.gz" ]; then
    ln -s "$archive" "rustc-$version-src.tar.gz" || return $?
  fi
  if [ ! -f "rustc-$version-src.patch" ]; then
    echo "mrustc-ascent-dev: missing rustc-$version-src.patch" >&2
    return 1
  fi
  prepare_rustc_source "$version" "$archive" || return $?

  local rc
  sccache_stats
  # run_logged is tested by its caller, so Bash suppresses errexit inside this
  # function. Keep the phases in one conditional chain to stop at first failure.
  if make -j "$CORES" CXX="$cached_cxx" all &&
    make -j "$CORES" CXX="$cached_cxx" -C tools/minicargo &&
    make -j "$CORES" CXX="$cached_cxx" -C tools/testrunner &&
    make -f minicargo.mk LIBS &&
    make test &&
    make local_tests &&
    RUSTC_INSTALL_BINDIR=bin make -f minicargo.mk "output-$version/rustc" &&
    LIBGIT2_SYS_USE_PKG_CONFIG=1 make -f minicargo.mk "output-$version/cargo" &&
    "$RUSTC_CHAIN_STAGE0_SMOKE" "$stage0" "$version" "$sample" &&
    make -C run_rustc RUSTC_VERSION="$version" PARLEVEL="$MINICARGO_JOBS" \
      "output-$version/prefix-s/bin/hello_world" &&
    test "$("$hello")" = "Hello, world!"; then
    rc=0
  else
    rc=$?
  fi
  sccache_stats
  return "$rc"
}

build_target() {
  write_plan >/dev/null
  local version hash log rustc_version
  version=$(jq -r '."target-version"' "$PLAN")
  hash=$(jq -r '."source-hash"' "$PLAN")
  log="$LOGS/direct-$version.log"
  export SCCACHE_BASEDIRS="$WORKTREE${SCCACHE_BASEDIRS:+:$SCCACHE_BASEDIRS}"

  begin_attempt "$version"
  printf '\n=== direct mrustc build %s ===\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$log"
  if ! run_logged "$log" direct_build_commands "$version" "$hash"; then
    record_failure "$version" "direct mrustc stage0 build" "$log"
    return $?
  fi
  if ! rustc_version=$("$RUSTC_CHAIN_STAGE0_SMOKE" \
    "$(stage0_dir_for "$version")" "$version" \
    "$WORKTREE/$(sample_relative_for "$version")"); then
    record_failure "$version" "direct stage0 smoke" "$log"
    return $?
  fi

  state_patch "$version" "$(jq -n \
    --arg stage0 "$(stage0_dir_for "$version")" \
    --arg commit "$(head_sha)" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg rustcVersion "$rustc_version" \
    '{status:"developed", mode:"direct-mrustc", "stage0-dir":$stage0,
      "developed-at-commit":$commit, "developed-at":$at,
      "rustc-version":$rustcVersion, "compile-smoke":"passed",
      "stage0-hello-smoke":"passed", "log-tail-path":null}')"
  rm -f "$DESIGN_DIR/stage-report.md" "$PROOF"
}

write_proof() {
  write_plan >/dev/null
  local version stage0 sample rustc_version now
  version=$(jq -r '."target-version"' "$PLAN")
  stage0=$(jq -r '."stage0-dir"' "$PLAN")
  sample=$(jq -r '."smoke-sample"' "$PLAN")
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  if [ -n "$(git -C "$WORKTREE" status --porcelain --untracked-files=normal)" ]; then
    echo "mrustc-ascent-dev: commit all relevant tracked files before proving" >&2
    rm -f "$PROOF"
    return 2
  fi
  if ! stage0_ok "$version"; then
    echo "mrustc-ascent-dev: direct stage0 is stale or fails its smoke gates; run build" >&2
    rm -f "$PROOF"
    return 4
  fi
  rustc_version=$("$RUSTC_CHAIN_STAGE0_SMOKE" "$stage0" "$version" "$sample")

  jq -n \
    --arg version "$version" \
    --arg stage0 "$stage0" \
    --arg sample "$sample" \
    --arg worktree "$WORKTREE" \
    --arg commit "$(head_sha)" \
    --arg at "$now" \
    --arg rustcVersion "$rustc_version" \
    '{
      schema: 2,
      status: "passed",
      mode: "direct-mrustc",
      version: $version,
      "target-version": $version,
      "stage0-dir": $stage0,
      "smoke-sample": $sample,
      worktree: $worktree,
      "branch-commit": $commit,
      "rustc-version": $rustcVersion,
      "compile-smoke": "passed",
      "stage0-hello-smoke": "passed",
      "proved-at": $at
    }' > "$PROOF"

  state_patch "$version" "$(jq -n \
    --arg commit "$(head_sha)" --arg at "$now" \
    '{status:"proved", mode:"direct-mrustc",
      "proved-at-commit":$commit, "proved-at":$at,
      "compile-smoke":"passed", "stage0-hello-smoke":"passed"}')"
  cat "$PROOF"
}

prove_target() {
  if [ -n "$(git -C "$WORKTREE" status --porcelain --untracked-files=normal)" ]; then
    echo "mrustc-ascent-dev: commit all relevant tracked files before proving" >&2
    rm -f "$PROOF"
    return 2
  fi
  # Re-run the make graph after the commit. This is incremental, but it binds
  # the final compiler artifacts to the exact clean source state being proved.
  build_target
  write_proof
}

case "${1:-}" in
  plan)
    write_plan
    ;;
  build)
    build_target
    ;;
  prove)
    prove_target
    ;;
  status)
    [ -s "$PLAN" ] && cat "$PLAN"
    [ -s "$PROOF" ] && cat "$PROOF"
    ;;
  *)
    echo "usage: rustc-chain-dev {plan|build|prove|status}" >&2
    exit 2
    ;;
esac
