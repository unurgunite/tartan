/*
 * Clamps under if guards: the dominating conditions become Lean hypotheses
 * and filter the witness search.  The additive clamp with a length bound is
 * proved from its guard, and the one with a weaker guard is refuted only by
 * inputs that satisfy it.
 */
#include "ruby_stub.h"

long guarded_additive_refuted(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len >= 0 && len < 100) {
    if (orig_len < pos + len) {
      len = orig_len - pos;
    }
  }
  return len;
}

long guarded_additive_bounded(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (pos >= 0 && pos <= 1000000 && len >= 0 && len <= 1000000) {
    if (orig_len < pos + len) {
      len = orig_len - pos;
    }
  }
  return len;
}

long guarded_subtractive(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (orig_len > pos) {
    if (len > orig_len - pos) {
      len = orig_len - pos;
    }
  }
  return len;
}

long else_negated(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len < 0) {
    return -1;
  } else {
    if (orig_len < pos + len) {
      len = orig_len - pos;
    }
  }
  return len;
}

long or_guard(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len < 0 || orig_len < len) {
    return -1;
  }
  if (orig_len < pos + len) {
    len = orig_len - pos;
  }
  return len;
}
