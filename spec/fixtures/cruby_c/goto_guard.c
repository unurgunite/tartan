#include "ruby_stub.h"

long after_goto(VALUE v) {
  goto done;
done:
  return (long)RSTRING_LEN(v);
}

long guarded_forward_goto(VALUE v, int mode) {
  if (RB_TYPE_P(v, T_STRING)) {
    if (mode) goto done;
    return (long)RSTRING_LEN(v);
  }
done:
  return 0;
}

long backward_goto(VALUE v) {
again:
  if (NIL_P(v)) return 0;
  v = rb_to_int(v);
  goto again;
  return (long)RSTRING_LEN(v);
}
