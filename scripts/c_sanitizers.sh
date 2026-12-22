#!/usr/bin/env bash
set -euo pipefail

# Builds the miniature CRuby payload model with AddressSanitizer and
# UndefinedBehaviorSanitizer twice over: the guarded access must run clean, and
# the unguarded access that the audit flags must be caught by the sanitizer.
# A clean unguarded run would mean the harness stopped proving anything.

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_file="$root/spec/fixtures/cruby_c/sanitizer/access.c"
clang_bin="${TARTAN_CLANG:-clang}"

if ! command -v "$clang_bin" >/dev/null 2>&1; then
  echo "c_sanitizers.sh: $clang_bin is not installed" >&2
  exit 2
fi

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
binary="$work_dir/access"

"$clang_bin" -fsanitize=address,undefined -fno-omit-frame-pointer -g -O1 \
  -Wall -Wextra -Werror -Wpedantic -o "$binary" "$source_file"

if ! "$binary" >"$work_dir/guarded.out" 2>"$work_dir/guarded.err"; then
  echo "c_sanitizers.sh: the guarded run failed" >&2
  cat "$work_dir/guarded.err" >&2
  exit 1
fi

if ! grep -q "guarded=6" "$work_dir/guarded.out"; then
  echo "c_sanitizers.sh: the guarded run did not reach the payload" >&2
  cat "$work_dir/guarded.out" >&2
  exit 1
fi

status=0
# The wrapper keeps the shell's own "Abort trap" note out of the log while the
# sanitizer report still lands in the file.
bash -c '"$1" --unguarded >"$2" 2>"$3"' _ \
  "$binary" "$work_dir/unguarded.out" "$work_dir/unguarded.err" 2>/dev/null || status=$?
if [ "$status" -eq 0 ]; then
  echo "c_sanitizers.sh: the unguarded run was not caught" >&2
  exit 1
fi
if ! grep -qE "AddressSanitizer|runtime error" "$work_dir/unguarded.err"; then
  echo "c_sanitizers.sh: the unguarded run failed without a sanitizer report" >&2
  cat "$work_dir/unguarded.err" >&2
  exit 1
fi

echo "c_sanitizers.sh: guarded run clean, unguarded read caught"
