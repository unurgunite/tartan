#!/usr/bin/env bash
# Re-measure the repository numbers quoted in README.md, COVERAGE.md and
# CHANGELOG.md.  External projects (docscribe) are snapshots and are not run.
#
# Usage: scripts/measure.sh [--check]
#   (no flag)  print each metric, its value and the command that took it
#   --check    fail (exit 1) when a metric differs from scripts/measurements.txt,
#              exit 2 when Lean or the built binary is unavailable
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v lake >/dev/null 2>&1 || [ ! -f lean/.lake/build/lib/lean/Tartan.olean ]; then
  echo "measure.sh: Lean is not available or lean/.lake is not built; run (cd lean && lake build)" >&2
  exit 2
fi
if [ ! -x bin/tartan ]; then
  echo "measure.sh: bin/tartan is missing; run ./scripts/with_prism.sh shards build" >&2
  exit 2
fi

corpus_out() {
  ./bin/tartan corpus "$1" | tail -1 | sed -E 's#^([0-9]+/[0-9]+) corpus files match$#\1#'
}
coverage_out() {
  ./bin/tartan coverage corpus/crystal corpus/ruby samples/crystal --format text
}
metric() {
  printf '%s\t%s\n' "$1" "$2"
}

corpus_crystal="$(corpus_out corpus/crystal)"
corpus_ruby="$(corpus_out corpus/ruby)"
coverage="$(coverage_out)"
field() {
  printf '%s\n' "$coverage" | sed -n "s/^  $1  *\([0-9.]*\)\$/\1/p" | head -1
}
reason() {
  printf '%s\n' "$coverage" | sed -n "s/^    $1  *\([0-9]*\)\$/\1/p" | head -1
}

metrics="$(
  metric corpus_crystal "$corpus_crystal"
  metric corpus_ruby "$corpus_ruby"
  metric coverage_total_methods "$(field 'total methods')"
  metric coverage_proven "$(field 'proven')"
  metric coverage_conditional "$(field 'conditional')"
  metric coverage_refuted "$(field 'refuted')"
  metric coverage_cutoff "$(field 'cutoff')"
  metric coverage_unproven_hypotheses "$(field 'unproven hypotheses')"
  metric coverage_proven_ratio "$(field 'proven ratio')"
  metric coverage_effective_ratio "$(field 'effective ratio')"
  metric cutoff_dynamic_dispatch "$(reason cutoff.dynamic_dispatch)"
  metric cutoff_external_dependency "$(reason cutoff.external_dependency)"
  metric cutoff_metaprogramming "$(reason cutoff.metaprogramming)"
  metric cutoff_missing_contract "$(reason cutoff.missing_contract)"
  metric cutoff_search_limit_exceeded "$(reason cutoff.search_limit_exceeded)"
  metric cutoff_unsupported_syntax "$(reason cutoff.unsupported_syntax)"
)"

if [ "${1:-}" = "--check" ]; then
  expected="scripts/measurements.txt"
  if [ ! -f "$expected" ]; then
    echo "measure.sh: $expected is missing" >&2
    exit 2
  fi
  failed=0
  while IFS=$'\t' read -r name value; do
    actual="$(printf '%s\n' "$metrics" | awk -F '\t' -v n="$name" '$1 == n { print $2 }')"
    if [ "$actual" != "$value" ]; then
      echo "measure.sh: $name is $actual, $expected says $value; update $expected and the matching docs line" >&2
      failed=1
    fi
  done < "$expected"
  exit "$failed"
fi

if [ -n "${1:-}" ]; then
  echo "usage: scripts/measure.sh [--check]" >&2
  exit 2
fi

while IFS=$'\t' read -r name value; do
  case "$name" in
    corpus_*) command="./bin/tartan corpus corpus/${name#corpus_}" ;;
    cutoff_*) command="./bin/tartan coverage corpus/crystal corpus/ruby samples/crystal --format text" ;;
    *) command="./bin/tartan coverage corpus/crystal corpus/ruby samples/crystal --format text" ;;
  esac
  printf '%-32s %-10s # %s\n' "$name" "$value" "$command"
done <<< "$metrics"
