#include "ruby_stub.h"

long unsafe_array(VALUE ary) {
  return RARRAY_LEN(ary);
}

char *unsafe_string(VALUE str) {
  return RSTRING_PTR(str);
}
