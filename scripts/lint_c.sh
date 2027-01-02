#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixtures="$root/spec/fixtures/cruby_c"
clang_bin="${TARTAN_CLANG:-clang}"

"$clang_bin" -fsyntax-only -Wall -Wextra -Werror -Wpedantic \
  -I "$fixtures" \
  "$fixtures/safe.c" \
  "$fixtures/unsafe.c" \
  "$fixtures/cruby_subset.c" \
  "$fixtures/inline_accessors.c" \
  "$fixtures/goto_guard.c" \
  "$fixtures/slice_clamp.c" \
  "$fixtures/slice_clamp_legacy.c" \
  "$fixtures/slice_clamp_pointer.c" \
  "$fixtures/clamp_forms.c" \
  "$fixtures/clamp_additive_reordered.c" \
  "$fixtures/clamp_unrecognised.c" \
  "$fixtures/bounds_guarded.c" \
  "$fixtures/bounds_unguarded.c" \
  "$fixtures/bounds_ptr_guarded.c" \
  "$fixtures/bounds_ptr_unguarded.c" \
  "$fixtures/branch_guard.c" \
  "$fixtures/cfg_joins.c" \
  "$fixtures/helper_guards_multi.c" \
  "$fixtures/dynamic_indices.c" \
  "$fixtures/goto_joins.c"
