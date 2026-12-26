#include "ruby_stub.h"

long guarded_after_check(VALUE value) {
  rb_check_type(value, T_STRING);
  return RSTRING_LEN(value);
}

long guarded_after_string_value(VALUE value) {
  StringValue(value);
  return RSTRING_LEN(value);
}

long rb_type_equality(VALUE value) {
  if (rb_type(value) == T_ARRAY) {
    return (long)RARRAY_LEN(value);
  }
  if (rb_type(value) != T_STRING) {
    return 0;
  }
  return RSTRING_LEN(value);
}

long ternary_guard(VALUE value) {
  if (1 ? RB_TYPE_P(value, T_ARRAY) : RB_TYPE_P(value, T_ARRAY)) {
    return (long)RARRAY_LEN(value);
  }
  return 0;
}

long constant_p_guard(VALUE value) {
  if (RB_TYPE_P_CONSTP(value, T_STRING)) {
    return RSTRING_LEN(value);
  }
  return 0;
}

long unguarded_getmem(VALUE value) {
  const char *ptr;
  long len;
  RSTRING_GETMEM(value, ptr, len);
  return len;
}
