#!/usr/bin/env bash
# Reproducible timing numbers for README.md and CHANGELOG.md.  Lean makes the
# wall time noisy, so every metric is the median of N cold runs after one
# warm-up, with the proof cache disabled so a "hit" is a warm OS page cache
# rather than a stored verdict.  lake build is what warms it.
#
# Usage: scripts/benchmark.sh [--check]
#   (no flag)  print each metric, its value and the command that took it
#   --check    fail (exit 1) when a metric is more than the budget recorded in
#              scripts/benchmarks.txt, exit 2 when Lean or the binary is missing
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v lake >/dev/null 2>&1 || [ ! -f lean/.lake/build/lib/lean/Tartan.olean ]; then
  echo "benchmark.sh: Lean is not available or lean/.lake is not built; run (cd lean && lake build)" >&2
  exit 2
fi
if [ ! -x bin/tartan ]; then
  echo "benchmark.sh: bin/tartan is missing; run ./scripts/with_prism.sh shards build" >&2
  exit 2
fi

repeats="${BENCHMARK_REPEATS:-5}"

# Median of the cold wall-clock milliseconds of "$@" after one warm-up run.
timed() {
  "$@" >/dev/null 2>&1 || true   # warm-up: page cache, executable, oleans
  local -a samples=()
  local i=0 start end
  while [ "$i" -lt "$repeats" ]; do
    start="$(date +%s%N)"
    "$@" >/dev/null 2>&1 || true
    end="$(date +%s%N)"
    samples+=("$(( (end - start) / 1000000 ))")
    i=$(( i + 1 ))
  done
  printf '%s\n' "${samples[@]}" | sort -n | awk -v r="$repeats" 'NR == int((r + 1) / 2) { print }'
}

metrics="$(
  printf 'lean_cold_ms\t%s\n' "$(timed lake --directory lean env lean lean/Tartan/Subtyping.lean)"
  printf 'verify_demo_cold_ms\t%s\n' "$(timed env TARTAN_NO_CACHE=1 ./bin/tartan verify samples/crystal/demo.cr)"
  printf 'verify_demo_cached_ms\t%s\n' "$(timed ./bin/tartan verify samples/crystal/demo.cr)"
  printf 'translate_demo_ms\t%s\n' "$(timed ./bin/tartan ir samples/crystal/demo.cr)"
  printf 'coverage_corpus_cold_ms\t%s\n' "$(timed env TARTAN_NO_CACHE=1 ./bin/tartan coverage corpus/crystal)"
)"

if [ "${1:-}" = "--check" ]; then
  expected="scripts/benchmarks.txt"
  if [ ! -f "$expected" ]; then
    echo "benchmark.sh: $expected is missing" >&2
    exit 2
  fi
  failed=0
  while IFS=$'\t' read -r name budget; do
    case "$name" in ''|'#'*) continue ;; esac
    actual="$(printf '%s\n' "$metrics" | awk -F '\t' -v n="$name" '$1 == n { print $2 }')"
    if [ -z "$actual" ]; then
      echo "benchmark.sh: $name is missing from this run" >&2
      failed=1
      continue
    fi
    if [ "$actual" -gt "$budget" ]; then
      echo "benchmark.sh: $name is ${actual}ms, the budget is ${budget}ms; tune, or raise it in $expected with a reason" >&2
      failed=1
    fi
  done < <(grep -E '^[a-z_]+[[:blank:]]' "$expected")
  if [ "$failed" -ne 0 ]; then exit 1; fi
  echo "benchmark.sh: every metric is within its budget"
  exit 0
fi

if [ -n "${1:-}" ]; then
  echo "usage: scripts/benchmark.sh [--check]" >&2
  exit 2
fi

while IFS=$'\t' read -r name value; do
  printf '%-28s %-8s ms\n' "$name" "$value"
done <<< "$metrics"
