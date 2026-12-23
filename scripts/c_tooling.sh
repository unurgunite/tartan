#!/usr/bin/env bash
set -euo pipefail

# Deeper C tooling over the CRuby fixtures: clang-format, clang-tidy, cppcheck
# and the Clang static analyzer. With --real-headers the same tools also read a
# fixture that includes the headers of the CRuby build on the machine, so the
# stub is checked against the real VALUE, RArray and RString types.
#
# Pass --strict to fail when a tool is missing, which is how CI runs it;
# without --strict a missing tool is reported and skipped so the script stays
# usable on a machine that only has clang. Tool versions are pinned in
# .c-tooling-versions and installed by scripts/install_c_tools.sh, whose env.sh
# this script sources when it exists.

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
real_headers_file="$fixtures/real_headers.c"
bug_file="$fixtures/real_headers_bug.c"

strict=0
real_headers=0
self_test=0
for argument in "$@"; do
  case "$argument" in
    --strict) strict=1 ;;
    --real-headers) real_headers=1 ;;
    --self-test) self_test=1; real_headers=1 ;;
    *)
      echo "c_tooling.sh: unknown option $argument" >&2
      exit 2
      ;;
  esac
done

if [ -f "$root/.cache/c-tools/env.sh" ]; then
  # shellcheck disable=SC1091
  . "$root/.cache/c-tools/env.sh"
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

# performance-no-int-to-ptr is off because CRuby's own header accessors cast a
# VALUE to a pointer, which is the shape the stub mirrors.
checks='-*,bugprone-*,performance-*,-performance-no-int-to-ptr'

run_format() {
  if ! command -v "$format_bin" >/dev/null 2>&1; then
    skip "$format_bin" "clang-format"
    return
  fi
  "$format_bin" --dry-run --Werror "${files[@]}" "${headers[@]}" "$real_headers_file" "$bug_file"
  echo "c_tooling.sh: clang-format clean"
}

run_tidy() {
  if ! command -v "$tidy_bin" >/dev/null 2>&1; then
    skip "$tidy_bin" "clang-tidy"
    return
  fi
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

ruby_headers() {
  local ruby_bin="$1"
  local hdrdir archdir
  hdrdir="$("$ruby_bin" -rrbconfig -e 'print RbConfig::CONFIG["rubyhdrdir"]' 2>/dev/null || true)"
  archdir="$("$ruby_bin" -rrbconfig -e 'print RbConfig::CONFIG["rubyarchhdrdir"]' 2>/dev/null || true)"
  if [ -z "$hdrdir" ] || [ ! -d "$hdrdir" ]; then
    return 1
  fi
  printf '%s\n%s\n' "$hdrdir" "$archdir"
}

ruby_candidates() {
  local candidate
  # A rbenv checkout ships headers under its own prefix, which parse without the
  # platform quirks of the system Ruby's framework headers, so it comes first.
  if [ -n "${HOME:-}" ] && [ -d "$HOME/.rbenv/versions" ]; then
    while IFS= read -r candidate; do
      [ -x "$candidate" ] && echo "$candidate"
    done < <(find "$HOME/.rbenv/versions" -maxdepth 3 -path '*/bin/ruby' \( -type f -o -type l \) 2>/dev/null | sort -V -r)
  fi
  if candidate="$(command -v ruby 2>/dev/null)"; then
    echo "$candidate"
  fi
}

# clang-tidy and the analyzer shipped by pip are not Apple clang, so on macOS
# they only find the SDK headers when the sysroot is spelled out.
sysroot_flags() {
  local sysroot
  if command -v xcrun >/dev/null 2>&1; then
    sysroot="$(xcrun --show-sdk-path 2>/dev/null || true)"
    if [ -n "$sysroot" ] && [ -d "$sysroot" ]; then
      printf '%s\n%s\n' "-isysroot" "$sysroot"
    fi
  fi
}

# Meta-programming macros in CRuby's headers need a compiler that accepts the
# C version they were written for; a runtime we cannot parse is skipped rather
# than reported as a finding.
usable_ruby() {
  local candidate dirs hdrdir archdir includes flag
  if ! command -v "$clang_bin" >/dev/null 2>&1; then
    return 1
  fi
  local probe
  probe="$(mktemp -d)/probe.c"
  printf '#include <ruby.h>\nint main(void) { return 0; }\n' >"$probe"
  for candidate in $(ruby_candidates); do
    dirs="$(ruby_headers "$candidate")" || continue
    hdrdir="$(printf '%s\n' "$dirs" | sed -n 1p)"
    archdir="$(printf '%s\n' "$dirs" | sed -n 2p)"
    includes=(-isystem "$hdrdir")
    if [ -n "$archdir" ] && [ -d "$archdir" ]; then
      includes+=(-isystem "$archdir")
    fi
    while IFS= read -r flag; do includes+=("$flag"); done < <(sysroot_flags)
    if "$clang_bin" -fsyntax-only -std=c99 "${includes[@]}" "$probe" >/dev/null 2>&1; then
      echo "$candidate"
      rm -rf "$(dirname "$probe")"
      return 0
    fi
  done
  rm -rf "$(dirname "$probe")"
  return 1
}

run_real_headers() {
  local ruby_bin dirs hdrdir archdir includes flag
  if ! ruby_bin="$(usable_ruby)"; then
    skip "a Ruby with parseable CRuby headers" "the real CRuby headers"
    return
  fi
  dirs="$(ruby_headers "$ruby_bin")"
  hdrdir="$(printf '%s\n' "$dirs" | sed -n 1p)"
  archdir="$(printf '%s\n' "$dirs" | sed -n 2p)"
  includes=(-isystem "$hdrdir")
  if [ -n "$archdir" ] && [ -d "$archdir" ]; then
    includes+=(-isystem "$archdir")
  fi
  while IFS= read -r flag; do includes+=("$flag"); done < <(sysroot_flags)
  echo "c_tooling.sh: real CRuby headers from $ruby_bin ($hdrdir)"

  if command -v "$tidy_bin" >/dev/null 2>&1; then
    local output
    if ! output=$("$tidy_bin" -checks="$checks" -header-filter="^$real_headers_file$" \
      -warnings-as-errors='*' "$real_headers_file" -- -std=c99 "${includes[@]}" 2>&1); then
      echo "$output" >&2
      exit 1
    fi
    echo "c_tooling.sh: clang-tidy clean against the CRuby headers"
  else
    skip "$tidy_bin" "clang-tidy on the real CRuby headers"
  fi

  if command -v "$cppcheck_bin" >/dev/null 2>&1; then
    # cppcheck 2.x cannot parse some attribute macros CRuby's headers expand, so
    # header syntax errors and the flag-shift warning from internal/fl_type.h
    # are suppressed to keep the finding set about the fixture itself.
    "$cppcheck_bin" --enable=warning,performance --error-exitcode=1 --quiet \
      --suppress=syntaxError --suppress=shiftTooManyBitsSigned \
      -I "$hdrdir" ${archdir:+-I "$archdir"} "$real_headers_file"
    echo "c_tooling.sh: cppcheck clean against the CRuby headers"
  else
    skip "$cppcheck_bin" "cppcheck on the real CRuby headers"
  fi

  if command -v "$clang_bin" >/dev/null 2>&1; then
    "$clang_bin" --analyze -Xanalyzer -analyzer-output=text -std=c99 "${includes[@]}" \
      "$real_headers_file" -o /dev/null
    echo "c_tooling.sh: Clang static analyzer clean against the CRuby headers"
  else
    skip "$clang_bin" "the Clang static analyzer on the real CRuby headers"
  fi
}
# Proves the real-header pipeline is not blind: the deliberately broken fixture
# must produce a finding, and a clean report there would make the gate useless.
# Resolved up front so a machine that cannot run the self-test says so before
# any other gate reports, instead of failing halfway through the run.
precheck_self_test() {
  local dirs
  if ! SELFTEST_RUBY="$(usable_ruby)"; then
    echo "c_tooling.sh: the self-test needs a Ruby with parseable CRuby headers" >&2
    exit 2
  fi
  dirs="$(ruby_headers "$SELFTEST_RUBY")"
  SELFTEST_HDR="$(printf '%s\n' "$dirs" | sed -n 1p)"
  SELFTEST_ARCH="$(printf '%s\n' "$dirs" | sed -n 2p)"
}

run_self_test() {
  local hdrdir="$SELFTEST_HDR" archdir="$SELFTEST_ARCH" includes output status
  includes=(-I "$hdrdir")
  if [ -n "$archdir" ] && [ -d "$archdir" ]; then
    includes+=(-I "$archdir")
  fi

  if ! command -v "$cppcheck_bin" >/dev/null 2>&1; then
    echo "c_tooling.sh: the self-test needs cppcheck" >&2
    exit 2
  fi
  status=0
  output="$("$cppcheck_bin" --enable=warning,performance --error-exitcode=1 --quiet \
    --suppress=syntaxError --suppress=shiftTooManyBitsSigned \
    "${includes[@]}" "$bug_file" 2>&1)" || status=$?
  if [ "$status" -eq 0 ]; then
    echo "c_tooling.sh: the self-test fixture produced no finding" >&2
    exit 1
  fi
  if ! printf '%s' "$output" | grep -qE "memleak|useAfterFree|nullPointer"; then
    echo "c_tooling.sh: the self-test fixture failed without a recorded finding" >&2
    printf '%s\n' "$output" >&2
    exit 1
  fi
  echo "c_tooling.sh: self-test caught $(printf '%s' "$output" | grep -oE '\[[a-zA-Z]+\]' | head -n 1)"
}

if [ "$self_test" -eq 1 ]; then
  precheck_self_test
fi

run_format
run_tidy
run_cppcheck
run_analyzer
if [ "$real_headers" -eq 1 ]; then
  run_real_headers
fi

if [ "$self_test" -eq 1 ]; then
  run_self_test
fi

printf 'c_tooling.sh: clang-format %s, clang-tidy %s, cppcheck %s\n' \
  "$(command -v "$format_bin" >/dev/null 2>&1 && "$format_bin" --version | sed 's/.*version //' || echo absent)" \
  "$(command -v "$tidy_bin" >/dev/null 2>&1 && "$tidy_bin" --version | sed -n 's/.*LLVM version //p' | head -n 1 || echo absent)" \
  "$(command -v "$cppcheck_bin" >/dev/null 2>&1 && "$cppcheck_bin" --version | sed 's/.*Cppcheck //' || echo absent)"
