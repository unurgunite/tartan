#include "ruby_stub.h"

/* A statement helper that guards a value parameter after a flag. */
static void require_element_string(int flags, VALUE v) {
  (void)flags;
  if (!RB_TYPE_P(v, T_STRING)) {
    rb_raise(rb_eTypeError, "not a string");
  }
}

/* A guard on an element keyed by a local index stays distinct. */
long dynamic_index_guard(VALUE *values, long i) {
  if (!RB_TYPE_P(values[i], T_STRING)) {
    return 0;
  }
  return RSTRING_LEN(values[i]);
}

/* A different local index does not inherit the guard. */
long dynamic_index_other(VALUE *values, long i, long j) {
  if (!RB_TYPE_P(values[i], T_STRING)) {
    return 0;
  }
  return RSTRING_LEN(values[j]);
}

/* Assigning the index invalidates the element fact. */
long dynamic_index_reassigned(VALUE *values, long i) {
  if (!RB_TYPE_P(values[i], T_STRING)) {
    return 0;
  }
  i = 1;
  return RSTRING_LEN(values[i]);
}

/* A constant index keeps its own path. */
long constant_index_guard(VALUE *values) {
  if (!RB_TYPE_P(values[0], T_STRING)) {
    return 0;
  }
  return RSTRING_LEN(values[0]);
}

/* A helper call applies its guard to the matching element argument. */
long dynamic_index_helper_guard(VALUE *values, long i) {
  require_element_string(0, values[i]);
  return RSTRING_LEN(values[i]);
}

/* An index that is not a local variable or constant falls back to the base
 * variable and records a cutoff. */
long complex_index_fallback(VALUE *values, long i) {
  if (!RB_TYPE_P(values[i], T_STRING)) {
    return 0;
  }
  return RSTRING_LEN(values[i + 1]);
}
