#!/usr/bin/env bash

set -euo pipefail

prefix=${1:?usage: rustc-smoke.sh PREFIX EXPECTED_VERSION}
expected=${2:?usage: rustc-smoke.sh PREFIX EXPECTED_VERSION}
rustc="$prefix/bin/rustc"

if [ ! -x "$rustc" ]; then
  echo "rustc smoke: compiler is not executable: $rustc" >&2
  exit 1
fi

version_output=$($rustc --version)
read -r program actual_version _ <<<"$version_output"
if [ "$program" != rustc ] || [ "$actual_version" != "$expected" ]; then
  echo "rustc smoke: expected 'rustc $expected', got '$version_output'" >&2
  exit 1
fi

smoke_dir=$(mktemp -d)
trap 'rm -rf "$smoke_dir"' EXIT
cat > "$smoke_dir/main.rs" <<'EOF'
fn main() {
    println!("rustc-chain-smoke");
}
EOF

"$rustc" --crate-name rustc_chain_smoke --edition=2024 \
  "$smoke_dir/main.rs" -o "$smoke_dir/rustc-chain-smoke"
if [ "$("$smoke_dir/rustc-chain-smoke")" != rustc-chain-smoke ]; then
  echo "rustc smoke: compiled program produced unexpected output" >&2
  exit 1
fi

printf '%s\n' "$version_output"
