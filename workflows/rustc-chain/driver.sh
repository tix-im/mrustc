#!/usr/bin/env bash
#
# Immutable packaging driver for one already-developed rustc-chain frontier.
#
# Development is forbidden here. The ACP worker must first leave a passing
# dev-proof.json for the current feature-branch head. This driver then performs
# exactly one Nix package build, validates the resulting runtime outside the dev
# shell, gc-roots it, and checkpoints or completes the requested ascent.
#
# Exit contract:
#   0  requested target packaged
#   2  invalid configuration or stale/missing development proof
#   3  one frontier packaged; a later requested target remains
#   4  the single immutable package build failed

set -euo pipefail

: "${SOURCE_REPO:?SOURCE_REPO is required}"
: "${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
: "${DESIGN_DIR:?DESIGN_DIR is required}"
: "${RUSTC_CHAIN_PACKAGE_EXPR:?RUSTC_CHAIN_PACKAGE_EXPR is required}"
TARGET_VERSION=${TARGET_VERSION:-}
RUSTC_CHAIN_RUNTIME_LIBRARY_PATH=${RUSTC_CHAIN_RUNTIME_LIBRARY_PATH:-}

NIXARGS=(--extra-experimental-features "nix-command flakes")
STATE="$DESIGN_DIR/chain-state.json"
PROOF="$DESIGN_DIR/dev-proof.json"
LOGS="$DESIGN_DIR/stage-logs"
ROOTS="$DESIGN_DIR/gcroots"

mkdir -p "$LOGS" "$ROOTS"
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

state_top() {
  local patch=$1
  local tmp
  tmp=$(mktemp)
  jq --argjson p "$patch" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '. + $p | .["updated-at"] = $at' "$STATE" > "$tmp"
  mv "$tmp" "$STATE"
}

if ! git -C "$SOURCE_REPO" rev-parse --verify --quiet \
  "refs/heads/$FEATURE_BRANCH" >/dev/null; then
  echo "package: feature branch does not exist" >&2
  exit 2
fi
head_sha=$(git -C "$SOURCE_REPO" rev-parse "refs/heads/$FEATURE_BRANCH")

if [ ! -s "$PROOF" ] ||
  ! jq -e '.status == "passed"' "$PROOF" >/dev/null; then
  echo "package: missing passing dev-proof.json; development worker did not finish" >&2
  exit 2
fi

proof_sha=$(jq -r '."branch-commit" // empty' "$PROOF")
version=$(jq -r '.version // empty' "$PROOF")
proof_target=$(jq -r '."target-version" // empty' "$PROOF")
dev_prefix=$(jq -r '."dev-prefix" // empty' "$PROOF")
already_packaged=$(jq -r '."target-already-packaged" // false' "$PROOF")
if [ -z "$TARGET_VERSION" ]; then
  TARGET_VERSION=$proof_target
fi
if [ "$proof_sha" != "$head_sha" ]; then
  echo "package: development proof is stale for the current feature-branch head" >&2
  exit 2
fi
if [ -z "$version" ] || [ "$proof_target" != "$TARGET_VERSION" ]; then
  echo "package: development proof does not match the requested target" >&2
  exit 2
fi
if [ "$already_packaged" != true ]; then
  expected_prefix="$DESIGN_DIR/dev/stages/$version/prefix"
  if [ "$dev_prefix" != "$expected_prefix" ] ||
    [ ! -x "$dev_prefix/bin/rustc" ] ||
    [ ! -x "$dev_prefix/bin/cargo" ]; then
    echo "package: proof does not name the expected developed prefix" >&2
    exit 2
  fi
  if ! LD_LIBRARY_PATH="$RUSTC_CHAIN_RUNTIME_LIBRARY_PATH" \
    "$dev_prefix/bin/rustc" --version | grep -F "$version" >/dev/null; then
    echo "package: developed prefix no longer passes its version smoke" >&2
    exit 2
  fi
fi

reg_tmp=$(mktemp --suffix=.nix)
if ! git -C "$SOURCE_REPO" show "$FEATURE_BRANCH:chain-versions.nix" \
  > "$reg_tmp" 2>/dev/null; then
  echo "package: chain-versions.nix is not committed on the feature branch" >&2
  exit 2
fi
chain_json=$(nix "${NIXARGS[@]}" eval --impure --json --expr "import $reg_tmp")
rm -f "$reg_tmp"
if ! jq -e --arg v "$version" \
  '.chain[] | select(.version == $v)' <<<"$chain_json" >/dev/null; then
  echo "package: proof version $version is absent from the committed registry" >&2
  exit 2
fi

state_top "$(jq -n \
  --arg target "$TARGET_VERSION" \
  --arg branch "$FEATURE_BRANCH" \
  --arg repo "$SOURCE_REPO" \
  '{"target-version":$target, "feature-branch":$branch, "source-repo":$repo}')"

log="$LOGS/rustc-$version.log"
attempts=$(jq -r --arg v "$version" \
  '(.stages[$v]["package-attempts"] // 0) + 1' "$STATE")
state_patch "$version" "$(jq -n \
  --arg commit "$head_sha" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson attempts "$attempts" \
  '{status:"packaging", "resolved-at-commit":$commit,
    "package-attempts":$attempts, "package-started-at":$at}')"

if [ "$already_packaged" = true ] &&
  [ -e "$ROOTS/rustc-$version" ]; then
  echo "package: target environment is already gc-rooted"
  duration=0
  out=$(readlink -f "$ROOTS/rustc-$version")
  build_ok=true
else
  echo "package: importing the proven prefix into one Nix environment"
  start=$(date +%s)
  if nix "${NIXARGS[@]}" build --impure \
    --expr "import $RUSTC_CHAIN_PACKAGE_EXPR" \
    --argstr source "$dev_prefix" \
    --argstr version "$version" \
    --out-link "$ROOTS/rustc-$version" \
    2> "$log"; then
    duration=$(($(date +%s) - start))
    out=$(readlink -f "$ROOTS/rustc-$version")
    build_ok=true
  else
    duration=$(($(date +%s) - start))
    build_ok=false
    out=""
  fi
fi

if [ "$build_ok" = true ]; then
  # Validate outside the development shell. This catches missing runtime
  # closure/RPATH handling that an LD_LIBRARY_PATH-rich shell would hide.
  if ! env -u LD_LIBRARY_PATH "$out/bin/rustc" --version |
    grep -F "$version" >/dev/null; then
    echo "package: packaged rustc failed its runtime version smoke" >> "$log"
    build_ok=false
  else
    smoke_dir=$(mktemp -d)
    printf 'fn main() { println!("Hello, world!"); }\n' > "$smoke_dir/hello.rs"
    if env -u LD_LIBRARY_PATH "$out/bin/rustc" \
      "$smoke_dir/hello.rs" -o "$smoke_dir/hello" &&
      [ "$("$smoke_dir/hello")" = "Hello, world!" ]; then
      build_ok=true
    else
      echo "package: packaged rustc failed hello-world smoke" >> "$log"
      build_ok=false
    fi
  fi
fi

if [ "$build_ok" != true ]; then
  tail_file="$LOGS/rustc-$version.tail.log"
  tail -n 240 "$log" > "$tail_file" 2>/dev/null || true
  {
    echo "# Immutable package failure: rustc $version"
    echo
    echo "- branch commit: \`$head_sha\`"
    echo "- package attempt: $attempts, failed after ${duration}s"
    echo "- developed prefix: \`$dev_prefix\`"
    echo "- development proof: passed for the same commit; rustc was not recompiled"
    echo "- full log: \`$log\`"
    echo
    echo "## Log tail"
    echo
    echo '```'
    cat "$tail_file"
    echo '```'
  } > "$DESIGN_DIR/stage-report.md"
  state_patch "$version" "$(jq -n \
    --argjson duration "$duration" --arg tail "$tail_file" \
    '{status:"package-failed", "package-duration-secs":$duration,
      "log-tail-path":$tail}')"
  state_top "$(jq -n --arg v "$version" \
    '{"last-exit":{"code":4, "failing-version":$v,
      phase:"immutable-package", "stage-report":"stage-report.md"}}')"
  echo "package: immutable build failed; no automatic rebuild loop" >&2
  exit 4
fi

rm -f "$DESIGN_DIR/stage-report.md"
state_patch "$version" "$(jq -n \
  --arg out "$out" \
  --arg source "$dev_prefix" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson duration "$duration" \
  '{status:"built", "out-path":$out,
    "packaged-from":$source,
    "package-duration-secs":$duration, "finished-at":$at,
    "log-tail-path":null}')"

if [ "$version" = "$TARGET_VERSION" ]; then
  state_top '{"last-exit":{"code":0}}'
  echo "package: target $TARGET_VERSION reached"
  exit 0
fi

state_top "$(jq -n --arg v "$version" \
  '{"last-exit":{"code":3, "packaged-version":$v}}')"
echo "package: frontier $version packaged; resubmit for the next version iteration"
exit 3
