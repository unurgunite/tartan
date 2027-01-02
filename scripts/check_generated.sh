#!/usr/bin/env bash
# Fail when the committed Lean goldens or the embedded emitter digest drift.
set -euo pipefail

root="${TARTAN_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$root"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

generator="${TARTAN_GENERATE_CMD:-./scripts/with_prism.sh crystal run scripts/generate_golden.cr}"
if ! TARTAN_GOLDEN_OUT="$tmp" bash -c "$generator" >/dev/null; then
  echo "check_generated.sh: the golden generator failed" >&2
  exit 2
fi

if [[ ! -d "$tmp/Generated" || ! -f "$tmp/Generated.lean" || ! -f "$tmp/LawPool.lean" ]]; then
  echo "check_generated.sh: the golden generator did not write Generated, Generated.lean and LawPool.lean" >&2
  exit 2
fi

if ! diff -ru lean/Tartan/Tests/Generated "$tmp/Generated"; then
  echo "check_generated.sh: golden Lean modules differ from the generator output; run crystal run scripts/generate_golden.cr" >&2
  exit 1
fi

if ! diff -u lean/Tartan/Tests/Generated.lean "$tmp/Generated.lean"; then
  echo "check_generated.sh: Generated.lean differs from the generator output; run crystal run scripts/generate_golden.cr" >&2
  exit 1
fi

if ! diff -u lean/Tartan/Tests/LawPool.lean "$tmp/LawPool.lean"; then
  echo "check_generated.sh: LawPool.lean differs from the generator output; run crystal run scripts/generate_golden.cr" >&2
  exit 1
fi

expected="$(./scripts/with_prism.sh crystal run scripts/emitter_digest.cr)"
actual="$(./scripts/with_prism.sh crystal eval 'require "./src/tartan"; print Tartan::Cache.emitter_digest')"
if [[ "$expected" != "$actual" ]]; then
  echo "check_generated.sh: embedded emitter digest differs from scripts/emitter_digest.cr; rebuild after emitter changes" >&2
  exit 1
fi

echo "check_generated.sh: golden modules, law pool and emitter digest match"
