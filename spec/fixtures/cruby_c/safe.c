#include "ruby_stub.h"

long safe_array(VALUE ary) {
  if (RB_TYPE_P(ary, T_ARRAY)) {
    return RARRAY_LEN(ary);
  }
  return 0;
}

char *safe_string(VALUE str) {
  Check_Type(str, T_STRING);
  return RSTRING_PTR(str);
}
