#include "ruby_stub.h"

/* Both arms guard the same variable, so the guard holds after the join. */
long join_both_arms_guard(VALUE v, int mode) {
  if (mode) {
    if (!RB_TYPE_P(v, T_STRING)) {
      return 0;
    }
  } else {
    if (!RB_TYPE_P(v, T_STRING)) {
      return 0;
    }
  }
  return RSTRING_LEN(v);
}

/* Only the then arm guards, so the join drops the guard and the access is
 * reported as unguarded instead of trusting one arm. */
long join_one_arm_guard(VALUE v, int mode) {
  if (mode) {
    if (!RB_TYPE_P(v, T_STRING)) {
      return 0;
    }
  }
  return RSTRING_LEN(v);
}

/* A guard established before the loop survives the loop head when the body
 * does not assign the variable. */
long loop_keeps_guard(VALUE v, int count) {
  if (!RB_TYPE_P(v, T_STRING)) {
    return 0;
  }
  while (count > 0) {
    count -= (int)RSTRING_LEN(v);
  }
  return 0;
}

/* The loop body writes the guarded variable, so the guard does not hold on
 * the back edge and the loop head drops it. */
long loop_writes_guard(VALUE v, int count) {
  if (!RB_TYPE_P(v, T_STRING)) {
    return 0;
  }
  while (count > 0) {
    v = 0;
    count--;
  }
  return (long)RSTRING_LEN(v);
}

/* A label reached only by guarded gotos keeps the guard. */
long label_all_guarded(VALUE v, int mode) {
  if (!RB_TYPE_P(v, T_STRING)) {
    return 0;
  }
  if (mode) {
    goto use;
  }
use:
  return (long)RSTRING_LEN(v);
}
