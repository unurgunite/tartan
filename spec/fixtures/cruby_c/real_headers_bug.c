/*
 * A deliberately broken translation unit over the real CRuby headers, used by
 * `scripts/c_tooling.sh --self-test` to show that cppcheck, clang-tidy and the
 * analyzer really do read this code path instead of reporting a blind clean.
 */
#include <ruby.h>

VALUE buggy_copy(VALUE str) {
  if (!RB_TYPE_P(str, T_STRING)) {
    return Qnil;
  }
  long length = RSTRING_LEN(str);
  char *copy = malloc((size_t)length + 1);
  memcpy(copy, RSTRING_PTR(str), (size_t)length);
  copy[length] = '\0';
  /* The copy is never freed and never returned. */
  return Qnil;
}
