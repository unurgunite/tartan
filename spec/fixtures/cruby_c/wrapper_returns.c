#include "ruby_stub.h"

VALUE string_wrapper(VALUE value) {
  StringValue(value);
  return value;
}

long wrapper_result_access(VALUE value) {
  VALUE converted = string_wrapper(value);
  return RSTRING_LEN(converted);
}

long inline_factory_access(VALUE value) {
  VALUE copied = rb_str_new_cstr("abc");
  long from_variable = RSTRING_LEN(copied);
  long inline_call = RSTRING_LEN(rb_str_new_cstr("abc"));
  long from_symbol = RSTRING_LEN(rb_sym2str(value));
  return from_variable + inline_call + from_symbol;
}
