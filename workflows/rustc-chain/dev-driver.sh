#!/usr/bin/env bash
#
# Mutable development driver for one rustc-chain frontier.
#
# This script runs inside the rustc-chain dev shell. It deliberately builds in
# the linked feature worktree and $DESIGN_DIR/dev instead of asking Nix to
# rebuild a derivation after every edit. Nix is used only for cheap registry
# evaluation and verified source fetching. The immutable package build happens
# later, after dev-proof.json matches the feature branch head.

set -euo pipefail

: "${SOURCE_REPO:?SOURCE_REPO is required}"
: "${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
: "${DESIGN_DIR:?DESIGN_DIR is required}"
TARGET_VERSION=${TARGET_VERSION:-}
: "${RUSTC_CHAIN_ROOT_VERSION:?RUSTC_CHAIN_ROOT_VERSION is required}"
: "${RUSTC_CHAIN_ROOT_SRC:?RUSTC_CHAIN_ROOT_SRC is required}"
: "${RUSTC_CHAIN_ROOT_TARGET:?RUSTC_CHAIN_ROOT_TARGET is required}"
: "${RUSTC_CHAIN_ROOT_MRUSTC_TARGET:?RUSTC_CHAIN_ROOT_MRUSTC_TARGET is required}"
: "${RUSTC_CHAIN_ROOT_OUTDIR_SUF:?RUSTC_CHAIN_ROOT_OUTDIR_SUF is required}"
: "${RUSTC_CHAIN_SCCACHE_WRAPPER:?RUSTC_CHAIN_SCCACHE_WRAPPER is required}"

NIXARGS=(--extra-experimental-features "nix-command flakes")
STATE="$DESIGN_DIR/chain-state.json"
PLAN="$DESIGN_DIR/dev-plan.json"
PROOF="$DESIGN_DIR/dev-proof.json"
DEV="$DESIGN_DIR/dev"
LOGS="$DESIGN_DIR/dev-logs"
CORES=${RUSTC_CHAIN_CORES:-${NIX_BUILD_CORES:-$(nproc)}}

export RUSTC_WRAPPER="${RUSTC_WRAPPER:-$RUSTC_CHAIN_SCCACHE_WRAPPER}"
unset CARGO_INCREMENTAL
if [ -z "${SCCACHE_DIR:-}" ]; then
  if [ -n "${TIX_PROJECT_CACHE_DIR:-}" ]; then
    SCCACHE_DIR="$TIX_PROJECT_CACHE_DIR/sccache"
  else
    SCCACHE_DIR="$DEV/cache/sccache"
  fi
fi
export SCCACHE_DIR
export SCCACHE_CACHE_SIZE="${SCCACHE_CACHE_SIZE:-50G}"
mkdir -p "$SCCACHE_DIR"
if [ -z "${SCCACHE_SERVER_UDS:-}" ]; then
  SCCACHE_SERVER_UDS="${XDG_RUNTIME_DIR:-/tmp}/sccache-$(printf %s "$SCCACHE_DIR" | cksum | cut -d' ' -f1).sock"
fi
export SCCACHE_SERVER_UDS

mkdir -p "$DEV" "$LOGS" "$DESIGN_DIR/gcroots"
[ -s "$STATE" ] || printf '{"schema":2,"stages":{}}\n' > "$STATE"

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
  echo "rustc-chain-dev: feature branch worktree not found" >&2
  exit 2
fi

head_sha() {
  git -C "$WORKTREE" rev-parse HEAD
}

registry_json() {
  nix "${NIXARGS[@]}" eval --impure --json --expr "import $WORKTREE/chain-versions.nix"
}

toolchain_version_ok() {
  local prefix=$1
  local version=$2
  [ -x "$prefix/bin/rustc" ] &&
    [ -x "$prefix/bin/cargo" ] &&
    "$prefix/bin/rustc" --version 2>/dev/null | grep -F "$version" >/dev/null
}

gcroot_for() {
  local version=$1
  local link
  for link in \
    "$DESIGN_DIR/gcroots/rustc-$version" \
    "$DESIGN_DIR/gcroots/rustc-$version-toolchain"; do
    if [ -e "$link" ] && toolchain_version_ok "$link" "$version"; then
      readlink -f "$link"
      return
    fi
  done
}

dev_prefix_for() {
  local version=$1
  if [ "$version" = "$RUSTC_CHAIN_ROOT_VERSION" ]; then
    printf '%s/run_rustc/output%s/prefix\n' "$WORKTREE" "$RUSTC_CHAIN_ROOT_OUTDIR_SUF"
  else
    printf '%s/stages/%s/prefix\n' "$DEV" "$version"
  fi
}

usable_toolchain_for() {
  local version=$1
  local candidate
  candidate=$(gcroot_for "$version")
  if [ -n "$candidate" ]; then
    printf '%s\n' "$candidate"
    return
  fi
  candidate=$(dev_prefix_for "$version")
  if toolchain_version_ok "$candidate" "$version"; then
    printf '%s\n' "$candidate"
  fi
}

write_plan() {
  local registry
  local root_toolchain frontier="" previous="" previous_toolchain=""
  local development_ready=false packaged_target=false
  registry=$(registry_json)
  if [ -z "$TARGET_VERSION" ]; then
    TARGET_VERSION=$(jq -r '.chain[-1].version' <<<"$registry")
  fi

  if ! jq -e --arg target "$TARGET_VERSION" \
    '.chain[] | select(.version == $target)' <<<"$registry" >/dev/null; then
    echo "rustc-chain-dev: target $TARGET_VERSION is not in chain-versions.nix" >&2
    exit 2
  fi

  root_toolchain=$(usable_toolchain_for "$RUSTC_CHAIN_ROOT_VERSION")
  previous=$RUSTC_CHAIN_ROOT_VERSION
  previous_toolchain=$root_toolchain

  while IFS= read -r version; do
    local packaged
    packaged=$(gcroot_for "$version")
    if [ -z "$frontier" ] && [ -z "$packaged" ]; then
      frontier=$version
      if toolchain_version_ok "$(dev_prefix_for "$version")" "$version"; then
        development_ready=true
      fi
      break
    fi
    if [ -n "$packaged" ]; then
      previous=$version
      previous_toolchain=$packaged
    fi
    if [ "$version" = "$TARGET_VERSION" ]; then
      packaged_target=true
      break
    fi
  done < <(jq -r --arg target "$TARGET_VERSION" \
    '.chain | map(.version) | .[:(index($target) + 1)][]' <<<"$registry")

  if [ "$packaged_target" = true ]; then
    frontier=$TARGET_VERSION
    development_ready=true
  elif [ -z "$frontier" ]; then
    echo "rustc-chain-dev: could not locate a frontier at or before $TARGET_VERSION" >&2
    exit 2
  fi

  local root_needed=false
  if [ -z "$previous_toolchain" ]; then
    if [ "$previous" != "$RUSTC_CHAIN_ROOT_VERSION" ]; then
      echo "rustc-chain-dev: missing previous toolchain $previous" >&2
      exit 2
    fi
    root_needed=true
  fi

  jq -n \
    --arg target "$TARGET_VERSION" \
    --arg frontier "$frontier" \
    --arg previous "$previous" \
    --arg previousToolchain "$previous_toolchain" \
    --arg worktree "$WORKTREE" \
    --arg commit "$(head_sha)" \
    --argjson rootNeeded "$root_needed" \
    --argjson developmentReady "$development_ready" \
    --argjson packagedTarget "$packaged_target" \
    '{
      schema: 1,
      "target-version": $target,
      "frontier-version": $frontier,
      "previous-version": $previous,
      "previous-toolchain": $previousToolchain,
      "root-needed": $rootNeeded,
      "development-ready": $developmentReady,
      "target-packaged": $packagedTarget,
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
  echo "rustc-chain-dev: sccache dir=$SCCACHE_DIR"
  echo "rustc-chain-dev: sccache basedirs=${SCCACHE_BASEDIRS:-none}"
  sccache --show-stats 2>/dev/null || true
}

begin_attempt() {
  local version=$1
  local phase=$2
  local attempts
  attempts=$(jq -r --arg v "$version" \
    '(.stages[$v]["dev-attempts"] // 0) + 1' "$STATE")
  state_patch "$version" "$(jq -n \
    --arg phase "$phase" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson attempts "$attempts" \
    '{status:"building", phase:$phase,
      "dev-attempts":$attempts, "dev-attempt-started-at":$at}')"
}

record_failure() {
  local version=$1
  local phase=$2
  local log=$3
  local attempts
  attempts=$(jq -r --arg v "$version" \
    '.stages[$v]["dev-attempts"] // 0' "$STATE")
  {
    echo "# Development failure: rustc $version"
    echo
    echo "- phase: \`$phase\`"
    echo "- branch commit: \`$(head_sha)\`"
    echo "- mutable build log: \`$log\`"
    echo "- development attempt: $attempts"
    echo
    echo "## Log tail"
    echo
    echo '```'
    tail -n 200 "$log" 2>/dev/null || true
    echo '```'
  } > "$DESIGN_DIR/stage-report.md"
  state_patch "$version" "$(jq -n --arg phase "$phase" --arg log "$log" \
    --argjson attempts "$attempts" \
    '{status:"development-failed", phase:$phase,
      "dev-attempts":$attempts, "log-tail-path":$log}')"
  rm -f "$PROOF"
  echo "rustc-chain-dev: $phase failed for $version" >&2
  return 4
}

root_build_commands() {
  cd "$WORKTREE"
  export HOME="$DEV/home"
  export TMPDIR="$DEV/tmp"
  export RUSTC_VERSION="$RUSTC_CHAIN_ROOT_VERSION"
  export MRUSTC_TARGET_VER="$RUSTC_CHAIN_ROOT_MRUSTC_TARGET"
  export OUTDIR_SUF="$RUSTC_CHAIN_ROOT_OUTDIR_SUF"
  export PARLEVEL=1
  export LLVM_CMAKE_OPTS_EXTRA=""
  mkdir -p "$HOME" "$TMPDIR"

  make all
  make -C tools/minicargo
  if [ ! -f "rustc-$RUSTC_VERSION-src.tar.gz" ]; then
    cp "$RUSTC_CHAIN_ROOT_SRC" "rustc-$RUSTC_VERSION-src.tar.gz"
  fi
  make RUSTCSRC
  make -f minicargo.mk LIBS
  RUSTC_INSTALL_BINDIR=bin make -f minicargo.mk "output$OUTDIR_SUF/rustc"
  LIBGIT2_SYS_USE_PKG_CONFIG=1 make -f minicargo.mk "output$OUTDIR_SUF/cargo"
  make -C run_rustc \
    RUSTC_VERSION="$RUSTC_VERSION" \
    RUSTC_TARGET="$RUSTC_CHAIN_ROOT_TARGET" \
    PARLEVEL="$CORES" all
}

build_root() {
  local log="$LOGS/root-$RUSTC_CHAIN_ROOT_VERSION.log"
  begin_attempt "$RUSTC_CHAIN_ROOT_VERSION" "mutable root build"
  printf '\n=== root build %s ===\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$log"
  if ! run_logged "$log" root_build_commands; then
    record_failure "$RUSTC_CHAIN_ROOT_VERSION" "mutable root build" "$log"
    return $?
  fi

  local prefix
  prefix=$(dev_prefix_for "$RUSTC_CHAIN_ROOT_VERSION")
  if ! toolchain_version_ok "$prefix" "$RUSTC_CHAIN_ROOT_VERSION"; then
    record_failure "$RUSTC_CHAIN_ROOT_VERSION" "root smoke test" "$log"
    return $?
  fi
  printf '%s\n' "$prefix"
}

prefetch_stage_source() {
  local version=$1
  local hash=$2
  local url="https://static.rust-lang.org/dist/rustc-$version-src.tar.gz"
  nix "${NIXARGS[@]}" store prefetch-file --json --expected-hash "$hash" "$url" |
    jq -r '.storePath'
}

sync_stage_patches() {
  local version=$1
  local source=$2
  local patch_dir="$WORKTREE/chain-patches/$version"
  [ -d "$patch_dir" ] || return 0

  local patch_file
  while IFS= read -r -d '' patch_file; do
    if patch -d "$source" -p1 --batch --dry-run -R < "$patch_file" >/dev/null 2>&1; then
      echo "rustc-chain-dev: patch already present: $(basename "$patch_file")"
    elif patch -d "$source" -p1 --batch --dry-run < "$patch_file" >/dev/null 2>&1; then
      patch -d "$source" -p1 --batch < "$patch_file"
    else
      echo "rustc-chain-dev: patch cannot be applied or recognized: $patch_file" >&2
      echo "Reconcile it with the persistent source tree; do not delete the build directory." >&2
      return 1
    fi
  done < <(find "$patch_dir" -maxdepth 1 -type f -name '*.patch' -print0 | sort -z)
}

stage_build_commands() {
  local version=$1
  local previous_toolchain=$2
  local source=$3
  local prefix=$4
  local home="$DEV/home"
  local tmp="$DEV/tmp"

  cd "$source"
  export HOME="$home"
  export TMPDIR="$tmp"
  mkdir -p "$HOME" "$TMPDIR" "$prefix"

  cat > config.toml <<EOF
[build]
rustc = "$previous_toolchain/bin/rustc"
cargo = "$previous_toolchain/bin/cargo"
ccache = "sccache"
vendor = true
extended = true
tools = ["cargo"]
docs = false
full-bootstrap = false

[install]
prefix = "$prefix"
sysconfdir = "etc"

[llvm]
ninja = true
download-ci-llvm = false

[rust]
channel = "stable"
EOF

  local rc=0
  sccache_stats
  python3 x.py install --stage 2 -j "$CORES" || rc=$?
  sccache_stats
  return "$rc"
}

build_stage() {
  local version=$1
  local previous_toolchain=$2
  local registry=$3
  local hash archive stage_dir source prefix log
  hash=$(jq -r --arg v "$version" \
    '.chain[] | select(.version == $v) | .srcHash' <<<"$registry")
  archive=$(prefetch_stage_source "$version" "$hash")
  stage_dir="$DEV/stages/$version"
  source="$stage_dir/source"
  prefix="$stage_dir/prefix"
  log="$LOGS/stage-$version.log"
  mkdir -p "$stage_dir"

  if [ ! -d "$source" ]; then
    local extract="$stage_dir/extract"
    mkdir -p "$extract"
    tar -xf "$archive" -C "$extract"
    mv "$extract/rustc-$version-src" "$source"
    rmdir "$extract"
  fi

  begin_attempt "$version" "mutable x.py build"
  if ! sync_stage_patches "$version" "$source"; then
    record_failure "$version" "patch synchronization" "$log"
    return $?
  fi

  printf '\n=== stage build %s ===\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$log"
  if ! run_logged "$log" stage_build_commands \
    "$version" "$previous_toolchain" "$source" "$prefix"; then
    record_failure "$version" "mutable x.py build" "$log"
    return $?
  fi

  if ! toolchain_version_ok "$prefix" "$version"; then
    record_failure "$version" "stage rustc version smoke" "$log"
    return $?
  fi
  printf 'fn main() { println!("Hello, world!"); }\n' > "$stage_dir/hello.rs"
  "$prefix/bin/rustc" "$stage_dir/hello.rs" -o "$stage_dir/hello"
  if [ "$("$stage_dir/hello")" != "Hello, world!" ]; then
    record_failure "$version" "stage hello-world smoke" "$log"
    return $?
  fi
  printf '%s\n' "$prefix"
}

write_proof() {
  local version=$1
  local prefix=$2
  local previous=$3
  local previous_toolchain=$4
  local target_packaged=$5
  local now
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  jq -n \
    --arg version "$version" \
    --arg target "$TARGET_VERSION" \
    --arg prefix "$prefix" \
    --arg previous "$previous" \
    --arg previousToolchain "$previous_toolchain" \
    --arg worktree "$WORKTREE" \
    --arg commit "$(head_sha)" \
    --arg at "$now" \
    --argjson targetPackaged "$target_packaged" \
    '{
      schema: 1,
      status: "passed",
      version: $version,
      "target-version": $target,
      "dev-prefix": $prefix,
      "previous-version": $previous,
      "previous-toolchain": $previousToolchain,
      "target-already-packaged": $targetPackaged,
      worktree: $worktree,
      "branch-commit": $commit,
      "proved-at": $at
    }' > "$PROOF"

  state_patch "$version" "$(jq -n \
    --arg prefix "$prefix" --arg commit "$(head_sha)" --arg at "$now" \
    '{status:"developed", "dev-prefix":$prefix,
      "developed-at-commit":$commit, "developed-at":$at,
      "log-tail-path":null}')"
  rm -f "$DESIGN_DIR/stage-report.md"
  cat "$PROOF"
}

build_frontier() {
  write_plan >/dev/null
  local registry frontier previous previous_toolchain root_needed target_packaged
  registry=$(registry_json)
  frontier=$(jq -r '."frontier-version"' "$PLAN")
  previous=$(jq -r '."previous-version"' "$PLAN")
  previous_toolchain=$(jq -r '."previous-toolchain"' "$PLAN")
  root_needed=$(jq -r '."root-needed"' "$PLAN")
  target_packaged=$(jq -r '."target-packaged"' "$PLAN")
  export SCCACHE_BASEDIRS="$DEV/stages/$frontier/source:$WORKTREE${SCCACHE_BASEDIRS:+:$SCCACHE_BASEDIRS}"

  if [ "$target_packaged" = true ]; then
    local packaged
    packaged=$(gcroot_for "$TARGET_VERSION")
    write_proof "$TARGET_VERSION" "$packaged" "$previous" "$previous_toolchain" true
    return
  fi

  if [ "$root_needed" = true ]; then
    build_root
    previous_toolchain=$(dev_prefix_for "$RUSTC_CHAIN_ROOT_VERSION")
  fi
  if [ -z "$previous_toolchain" ]; then
    previous_toolchain=$(usable_toolchain_for "$previous")
  fi
  if [ -z "$previous_toolchain" ]; then
    echo "rustc-chain-dev: no usable toolchain for previous stage $previous" >&2
    exit 2
  fi

  local prefix
  prefix=$(dev_prefix_for "$frontier")
  if ! toolchain_version_ok "$prefix" "$frontier"; then
    build_stage "$frontier" "$previous_toolchain" "$registry"
  fi
  write_proof "$frontier" "$prefix" "$previous" "$previous_toolchain" false
}

prove_frontier() {
  write_plan >/dev/null
  local frontier previous previous_toolchain target_packaged prefix
  frontier=$(jq -r '."frontier-version"' "$PLAN")
  previous=$(jq -r '."previous-version"' "$PLAN")
  previous_toolchain=$(jq -r '."previous-toolchain"' "$PLAN")
  target_packaged=$(jq -r '."target-packaged"' "$PLAN")
  if [ "$target_packaged" = true ]; then
    prefix=$(gcroot_for "$TARGET_VERSION")
  else
    prefix=$(dev_prefix_for "$frontier")
  fi
  if ! toolchain_version_ok "$prefix" "$frontier"; then
    echo "rustc-chain-dev: $frontier has no passing mutable toolchain; run build" >&2
    exit 4
  fi
  write_proof "$frontier" "$prefix" "$previous" "$previous_toolchain" "$target_packaged"
}

case "${1:-}" in
  plan)
    write_plan
    ;;
  build)
    build_frontier
    ;;
  prove)
    prove_frontier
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
