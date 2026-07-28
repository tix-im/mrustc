#!/usr/bin/env bash

set -euo pipefail

stage0=${1:?usage: stage0-smoke.sh STAGE0_DIR EXPECTED_VERSION SAMPLE}
expected=${2:?usage: stage0-smoke.sh STAGE0_DIR EXPECTED_VERSION SAMPLE}
sample=${3:?usage: stage0-smoke.sh STAGE0_DIR EXPECTED_VERSION SAMPLE}
rustc="$stage0/rustc"
cargo="$stage0/cargo"

if [ ! -x "$rustc" ] || [ ! -x "$cargo" ]; then
  echo "stage0 smoke: expected executable rustc and cargo in $stage0" >&2
  exit 1
fi
if [ ! -f "$sample" ]; then
  echo "stage0 smoke: sample does not exist: $sample" >&2
  exit 1
fi

version_output=$("$rustc" --version)
read -r program actual_version _ <<<"$version_output"
if [ "$program" != rustc ] || [ "$actual_version" != "$expected" ]; then
  echo "stage0 smoke: expected 'rustc $expected', got '$version_output'" >&2
  exit 1
fi

cargo_output=$("$cargo" --version)
if [[ "$cargo_output" != cargo\ * ]]; then
  echo "stage0 smoke: unexpected cargo version output: $cargo_output" >&2
  exit 1
fi

smoke_dir=$(mktemp -d)
trap 'rm -rf "$smoke_dir"' EXIT
"$rustc" "$sample" -o "$smoke_dir/no-core"
test -x "$smoke_dir/no-core"

printf '%s\n' "$version_output"
