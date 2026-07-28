#!/usr/bin/env bash
#
# Immutable packager for one already-developed direct mrustc stage0.
#
# The coding worker must leave a passing proof for the current feature-branch
# commit. This driver imports only the proven rustc, cargo, and mrustc-built
# libraries into one small Nix derivation. It never compiles rustc.

set -euo pipefail

: "${SOURCE_REPO:?SOURCE_REPO is required}"
: "${FEATURE_BRANCH:?FEATURE_BRANCH is required}"
: "${DESIGN_DIR:?DESIGN_DIR is required}"
: "${RUSTC_CHAIN_PACKAGE_EXPR:?RUSTC_CHAIN_PACKAGE_EXPR is required}"
: "${RUSTC_CHAIN_STAGE0_SMOKE:?RUSTC_CHAIN_STAGE0_SMOKE is required}"
TARGET_VERSION=${TARGET_VERSION:-}
RUSTC_CHAIN_RUNTIME_LIBRARY_PATH=${RUSTC_CHAIN_RUNTIME_LIBRARY_PATH:-}

NIXARGS=(--extra-experimental-features "nix-command flakes")
STATE="$DESIGN_DIR/chain-state.json"
PROOF="$DESIGN_DIR/dev-proof.json"
LOGS="$DESIGN_DIR/stage-logs"
ROOTS="$DESIGN_DIR/gcroots"

mkdir -p "$LOGS" "$ROOTS"
if [ ! -s "$STATE" ] || [ "$(jq -r '.schema // 0' "$STATE" 2>/dev/null || echo 0)" != 3 ]; then
  echo "package: direct-ascent state is not initialized" >&2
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
  ! jq -e '
    .status == "passed"
    and .mode == "direct-mrustc"
    and .["compile-smoke"] == "passed"
    and .["stage0-hello-smoke"] == "passed"
  ' "$PROOF" >/dev/null; then
  echo "package: missing passing direct-mrustc dev-proof.json" >&2
  exit 2
fi

proof_sha=$(jq -r '."branch-commit" // empty' "$PROOF")
version=$(jq -r '.version // empty' "$PROOF")
proof_target=$(jq -r '."target-version" // empty' "$PROOF")
worktree=$(jq -r '.worktree // empty' "$PROOF")
stage0=$(jq -r '."stage0-dir" // empty' "$PROOF")
sample=$(jq -r '."smoke-sample" // empty' "$PROOF")
if [ -z "$TARGET_VERSION" ]; then
  TARGET_VERSION=$proof_target
fi
if [ "$proof_sha" != "$head_sha" ]; then
  echo "package: development proof is stale for the feature-branch head" >&2
  exit 2
fi
if [ -z "$version" ] || [ "$version" != "$TARGET_VERSION" ] ||
  [ "$proof_target" != "$TARGET_VERSION" ]; then
  echo "package: development proof does not match the requested direct target" >&2
  exit 2
fi
if [ "$stage0" != "$worktree/output-$version" ] ||
  [[ "$sample" != "$worktree/"* ]] ||
  [ ! -d "$stage0" ] || [ ! -f "$sample" ]; then
  echo "package: proof does not name the expected worktree stage0 and sample" >&2
  exit 2
fi
if ! LD_LIBRARY_PATH="$RUSTC_CHAIN_RUNTIME_LIBRARY_PATH" \
  "$RUSTC_CHAIN_STAGE0_SMOKE" "$stage0" "$version" "$sample" >/dev/null; then
  echo "package: developed direct stage0 no longer passes its smoke gate" >&2
  exit 2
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
  echo "package: proof target $version is absent from the committed registry" >&2
  exit 2
fi

state_top "$(jq -n \
  --arg target "$TARGET_VERSION" \
  --arg branch "$FEATURE_BRANCH" \
  --arg repo "$SOURCE_REPO" \
  '{schema:3, mode:"direct-mrustc", "target-version":$target,
    "feature-branch":$branch, "source-repo":$repo}')"

log="$LOGS/direct-$version.log"
attempts=$(jq -r --arg v "$version" \
  '(.stages[$v]["package-attempts"] // 0) + 1' "$STATE")
state_patch "$version" "$(jq -n \
  --arg commit "$head_sha" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson attempts "$attempts" \
  '{status:"packaging", mode:"direct-mrustc",
    "resolved-at-commit":$commit,
    "package-attempts":$attempts, "package-started-at":$at}')"

package_input="$DESIGN_DIR/package-input/$version"
mkdir -p "$package_input"
find "$package_input" -mindepth 1 -maxdepth 1 -delete
shopt -s nullglob
for file in "$stage0"/*.rlib "$stage0"/*.hir; do
  cp "$file" "$package_input/"
done
cp "$stage0/rustc" "$stage0/cargo" "$package_input/"

echo "package: importing the proven direct mrustc stage0"
start=$(date +%s)
if nix "${NIXARGS[@]}" build --impure \
  --expr "import $RUSTC_CHAIN_PACKAGE_EXPR" \
  --argstr source "$package_input" \
  --argstr version "$version" \
  --out-link "$ROOTS/mrustc-stage0-$version" \
  2> "$log"; then
  duration=$(($(date +%s) - start))
  out=$(readlink -f "$ROOTS/mrustc-stage0-$version")
  packaged_stage0="$out/output-$version"
  build_ok=true
else
  duration=$(($(date +%s) - start))
  out=""
  packaged_stage0=""
  build_ok=false
fi

if [ "$build_ok" = true ]; then
  if rustc_version=$(env -u LD_LIBRARY_PATH \
    "$RUSTC_CHAIN_STAGE0_SMOKE" "$packaged_stage0" "$version" "$sample" \
    2>> "$log"); then
    build_ok=true
  else
    echo "package: packaged direct stage0 failed its compiler smoke" >> "$log"
    build_ok=false
  fi
fi

if [ "$build_ok" != true ]; then
  tail_file="$LOGS/direct-$version.tail.log"
  tail -n 240 "$log" > "$tail_file" 2>/dev/null || true
  {
    echo "# Immutable package failure: direct mrustc stage0 $version"
    echo
    echo "- branch commit: \`$head_sha\`"
    echo "- package attempt: $attempts, failed after ${duration}s"
    echo "- developed stage0: \`$stage0\`"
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
    '{status:"package-failed", mode:"direct-mrustc",
      "package-duration-secs":$duration, "log-tail-path":$tail}')"
  state_top "$(jq -n --arg v "$version" \
    '{"last-exit":{"code":4, "failing-version":$v,
      phase:"immutable-package", "stage-report":"stage-report.md"}}')"
  echo "package: immutable import failed; no automatic rebuild loop" >&2
  exit 4
fi

rm -f "$DESIGN_DIR/stage-report.md"
state_patch "$version" "$(jq -n \
  --arg out "$out" \
  --arg source "$stage0" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg rustcVersion "$rustc_version" \
  --arg commit "$head_sha" \
  --arg sample "$sample" \
  --argjson duration "$duration" \
  '{status:"built", mode:"direct-mrustc", "out-path":$out,
    "packaged-from":$source, "resolved-at-commit":$commit,
    "smoke-sample":$sample,
    "rustc-version":$rustcVersion, "compile-smoke":"passed",
    "development-hello-smoke":"passed",
    "package-duration-secs":$duration, "finished-at":$at,
    "log-tail-path":null}')"
state_top '{"last-exit":{"code":0}}'
echo "package: direct mrustc stage0 $version packaged"
