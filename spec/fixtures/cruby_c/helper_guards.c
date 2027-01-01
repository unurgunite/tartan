#include "ruby_stub.h"

/* A statement helper that leaves its parameter guarded on every return. */
static void require_string(VALUE v) {
  if (!RB_TYPE_P(v, T_STRING)) {
    rb_raise(rb_eTypeError, "not a string");
  }
}

/* A predicate helper that forwards the guard to its caller's condition. */
static int is_string(VALUE v) {
  return RB_TYPE_P(v, T_STRING);
}

/* A helper with a guard in one branch only: not enough to prove the guard. */
static int maybe_string(VALUE v) {
  if (RB_TYPE_P(v, T_STRING)) {
    return 1;
  }
  return 0;
}

long helper_statement_guard(VALUE v) {
  require_string(v);
  return RSTRING_LEN(v);
}

long helper_predicate_guard(VALUE v) {
  if (is_string(v)) {
    return RSTRING_LEN(v);
  }
  return 0;
}

long helper_unrecognized_guard(VALUE v) {
  if (maybe_string(v)) {
    return RSTRING_LEN(v);
  }
  return 0;
}

long unmodelled_or_guard(VALUE v, int mode) {
  if (RB_TYPE_P(v, T_STRING) || mode) {
    return RSTRING_LEN(v);
  }
  return 0;
}
