/*
 * The same accessor shapes as the rest of this directory, but compiled against
 * the headers of the CRuby build on the machine instead of ruby_stub.h, so
 * clang-tidy and cppcheck see the real VALUE, RArray and RString types.
 * `scripts/c_tooling.sh --real-headers` supplies the include paths; the file is
 * not part of the stub audit because it needs a Ruby installation to parse.
 */
#include <ruby.h>

long real_array_len(VALUE ary) {
  if (!RB_TYPE_P(ary, T_ARRAY)) {
    return -1;
  }
  return RARRAY_LEN(ary);
}

long real_string_len(VALUE str) {
  if (!RB_TYPE_P(str, T_STRING)) {
    return -1;
  }
  return RSTRING_LEN(str);
}

char *real_string_ptr(VALUE str) {
  if (!RB_TYPE_P(str, T_STRING)) {
    return 0;
  }
  return RSTRING_PTR(str);
}

VALUE real_array_first(VALUE ary) {
  if (!RB_TYPE_P(ary, T_ARRAY)) {
    return Qnil;
  }
  if (RARRAY_LEN(ary) == 0) {
    return Qnil;
  }
  return RARRAY_PTR(ary)[0];
}
