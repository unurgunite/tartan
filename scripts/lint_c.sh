#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixtures="$root/spec/fixtures/cruby_c"

clang -fsyntax-only -Wall -Wextra -Werror \
  -I "$fixtures" \
  "$fixtures/safe.c" \
  "$fixtures/unsafe.c"
