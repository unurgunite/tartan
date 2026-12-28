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

long factory_assignment(int mode) {
  VALUE str;
  switch (mode) {
  case 0:
    str = rb_str_new(0, 4);
    return RSTRING_LEN(str);
  default:
    return 0;
  }
}

long factory_declaration(int mode) {
  switch (mode) {
  case 0: {
    VALUE str = rb_str_new_cstr("abc");
    return RSTRING_LEN(str);
  }
  default:
    return 0;
  }
}

long statement_guard_in_switch(int mode, VALUE value) {
  switch (mode) {
  case 0:
    StringValue(value);
    return RSTRING_LEN(value);
  default:
    return 0;
  }
}

long factory_family(VALUE value) {
  VALUE copy = rb_str_dup(value);
  VALUE out = rb_str_encode(copy, 0, 0, 0);
  rb_str_cat(out, "x", 1);
  return RSTRING_LEN(out);
}

long non_string_result(VALUE value) {
  VALUE length = rb_str_length(value);
  return RSTRING_LEN(length);
}

long wrong_string_guard(VALUE value) {
  if (RB_TYPE_P(value, T_ARRAY)) {
    return RSTRING_LEN(value);
  }
  return 0;
}

long wrong_array_guard(VALUE value) {
  if (rb_type(value) == T_STRING) {
    return (long)RARRAY_LEN(value);
  }
  return 0;
}
