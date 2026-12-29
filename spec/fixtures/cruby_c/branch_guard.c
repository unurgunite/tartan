#include "ruby_stub.h"

/* The array guard holds only on the then-branch; the else access is reported
 * and its path facts record the negated guard. */
long one_branch_guard(VALUE ary) {
  if (RB_TYPE_P(ary, T_ARRAY)) {
    return RARRAY_LEN(ary);
  } else {
    return RSTRING_LEN(ary);
  }
}

/* An early return leaves the negated guard in force below. */
long early_return_negation(VALUE str) {
  if (!RB_TYPE_P(str, T_STRING)) {
    return 0;
  }
  return RSTRING_LEN(str);
}

/* rb_raise does not return, so the guard holds after the if just the same. */
long raise_negation(VALUE ary) {
  if (!RB_TYPE_P(ary, T_ARRAY)) {
    rb_raise(rb_eTypeError, "not an array");
  }
  return RARRAY_LEN(ary);
}

/* The label is reached by fallthrough with the guard and by goto from before
 * it without the guard, so the facts at the label are unknown. */
long label_guard_join(VALUE v, int mode) {
  if (mode) {
    goto use;
  }
  if (!RB_TYPE_P(v, T_STRING)) {
    goto use;
  }
use:
  return RSTRING_LEN(v);
}
