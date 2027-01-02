/*
 * Guards that do not soundly dominate the clamp must not become hypotheses:
 * a clamp after a non-terminating if, after a reassignment of the guarded
 * variable, and after a label a goto can reach.
 */
#include "ruby_stub.h"

long not_dominating(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len < 0) {
    len = 0;
  }
  if (orig_len < pos + len) {
    len = orig_len - pos;
  }
  return len;
}

long reassigned(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len < 0) {
    return -1;
  }
  len = len + 1;
  if (orig_len < pos + len) {
    len = orig_len - pos;
  }
  return len;
}

long bypassed_by_goto(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len >= 0) {
    if (pos < 0) {
      goto clamp;
    }
  clamp:
    if (orig_len < pos + len) {
      len = orig_len - pos;
    }
  }
  return len;
}
