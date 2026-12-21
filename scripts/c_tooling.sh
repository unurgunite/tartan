#!/usr/bin/env bash
set -euo pipefail

# Deeper C tooling over the CRuby fixtures: clang-format, clang-tidy, cppcheck
# and the Clang static analyzer. Pass --strict to fail when a tool is missing,
# which is how CI runs it; without --strict a missing tool is reported and
# skipped so the script stays usable on a machine that only has clang.

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixtures="$root/spec/fixtures/cruby_c"
files=(
  "$fixtures/safe.c"
  "$fixtures/unsafe.c"
  "$fixtures/cruby_subset.c"
  "$fixtures/inline_accessors.c"
  "$fixtures/control_flow.c"
)
headers=("$fixtures/inline_stub.h" "$fixtures/ruby_stub.h")

strict=0
if [ "${1:-}" = "--strict" ]; then
  strict=1
elif [ -n "${1:-}" ]; then
  echo "c_tooling.sh: unknown option $1" >&2
  exit 2
fi

clang_bin="${TARTAN_CLANG:-clang}"
format_bin="${TARTAN_CLANG_FORMAT:-clang-format}"
tidy_bin="${TARTAN_CLANG_TIDY:-clang-tidy}"
cppcheck_bin="${TARTAN_CPPCHECK:-cppcheck}"

skip() {
  if [ "$strict" -eq 1 ]; then
    echo "c_tooling.sh: $1 is not installed" >&2
    exit 2
  fi
  echo "c_tooling.sh: skipping $2 ($1 is not installed)"
}

run_format() {
  if ! command -v "$format_bin" >/dev/null 2>&1; then
    skip "$format_bin" "clang-format"
    return
  fi
  "$format_bin" --dry-run --Werror "${files[@]}" "${headers[@]}"
  echo "c_tooling.sh: clang-format clean"
}

run_tidy() {
  if ! command -v "$tidy_bin" >/dev/null 2>&1; then
    skip "$tidy_bin" "clang-tidy"
    return
  fi
  # performance-no-int-to-ptr is off because CRuby's own header accessors cast
  # a VALUE to a pointer, which is the shape the stub mirrors.
  local checks='-*,bugprone-*,performance-*,-performance-no-int-to-ptr'
  local output
  if ! output=$("$tidy_bin" -checks="$checks" -header-filter='.*cruby_c.*' -warnings-as-errors='*' \
    "${files[@]}" -- -I "$fixtures" -std=c11 2>&1); then
    echo "$output" >&2
    exit 1
  fi
  echo "c_tooling.sh: clang-tidy clean"
}

run_cppcheck() {
  if ! command -v "$cppcheck_bin" >/dev/null 2>&1; then
    skip "$cppcheck_bin" "cppcheck"
    return
  fi
  "$cppcheck_bin" --enable=warning,style,performance --error-exitcode=1 --quiet \
    -I "$fixtures" "${files[@]}"
  echo "c_tooling.sh: cppcheck clean"
}

run_analyzer() {
  if ! command -v "$clang_bin" >/dev/null 2>&1; then
    skip "$clang_bin" "the Clang static analyzer"
    return
  fi
  local file
  for file in "${files[@]}"; do
    "$clang_bin" --analyze -Xanalyzer -analyzer-output=text -std=c11 -I "$fixtures" "$file" -o /dev/null
  done
  echo "c_tooling.sh: Clang static analyzer clean"
}

run_format
run_tidy
run_cppcheck
run_analyzer
