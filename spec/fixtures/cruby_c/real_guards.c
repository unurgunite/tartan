#include "ruby_stub.h"

long guarded_after_check(VALUE value) {
  rb_check_type(value, T_STRING);
  return RSTRING_LEN(value);
}

long guarded_after_string_value(VALUE value) {
  StringValue(value);
  return RSTRING_LEN(value);
}

long rb_type_compare(VALUE value) {
  if (rb_type(value) == RUBY_T_ARRAY) {
    return (long)RARRAY_LEN(value);
  }
  return 0;
}

long unguarded_getmem(VALUE value) {
  const char *ptr;
  long len;
  RSTRING_GETMEM(value, ptr, len);
  return len;
}
