#include "ruby_stub.h"

VALUE early_return(VALUE ary) {
  if (!RB_TYPE_P(ary, T_ARRAY)) {
    return 0;
  }
  return LONG2NUM(RARRAY_LEN(ary));
}

VALUE negated_guard(VALUE ary) {
  if (!RB_TYPE_P(ary, T_ARRAY)) {
    return LONG2NUM(RARRAY_LEN(ary));
  }
  return 0;
}

VALUE while_guard(VALUE ary, int count) {
  while (count > 0) {
    if (!RB_TYPE_P(ary, T_ARRAY)) {
      return 0;
    }
    count -= (int)RARRAY_LEN(ary);
  }
  return 0;
}

VALUE while_condition_guard(VALUE ary, int count) {
  while (count > 0 && RB_TYPE_P(ary, T_ARRAY)) {
    count -= (int)RARRAY_LEN(ary);
  }
  return 0;
}

VALUE do_while_unguarded(VALUE ary) {
  do {
    return LONG2NUM(RARRAY_LEN(ary));
  } while (RB_TYPE_P(ary, T_ARRAY));
}

VALUE for_condition_guard(VALUE ary) {
  for (int i = 0; i < 1 && RB_TYPE_P(ary, T_ARRAY); i++) {
    return LONG2NUM(RARRAY_LEN(ary));
  }
  return 0;
}
