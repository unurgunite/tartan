#include "ruby_stub.h"

long switch_dispatch(VALUE v) {
  switch (rb_type(v)) {
  case T_STRING:
    return RSTRING_LEN(v);
  case T_ARRAY:
    return RARRAY_LEN(v);
  default:
    return 0;
  }
}

long switch_builtin(VALUE v) {
  switch (RB_BUILTIN_TYPE(v)) {
  case T_STRING:
    return RSTRING_LEN(v);
  default:
    return 0;
  }
}

long switch_wrong_branch(VALUE v) {
  switch (rb_type(v)) {
  case T_STRING:
    return RARRAY_LEN(v);
  default:
    return 0;
  }
}

long switch_default_access(VALUE v) {
  switch (rb_type(v)) {
  case T_STRING:
    return 0;
  default:
    return RSTRING_LEN(v);
  }
}

long switch_guard_does_not_leak(VALUE v) {
  switch (rb_type(v)) {
  case T_STRING:
    return 0;
  default:
    return 0;
  }
  return RSTRING_LEN(v);
}

long switch_fallthrough(VALUE v, int mode) {
  long n = 0;
  switch (rb_type(v)) {
  case T_STRING:
    n += (long)RSTRING_LEN(v);
    if (mode) {
      break;
    }
  case T_ARRAY:
    n += (long)RARRAY_LEN(v);
    break;
  default:
    n = 1;
  }
  return n;
}

long switch_after_break(VALUE v) {
  switch (rb_type(v)) {
  case T_STRING:
    break;
    return (long)RSTRING_LEN(v);
  case T_ARRAY:
    return (long)RARRAY_LEN(v);
  default:
    return 0;
  }
}
