/*
 * Additional equivalent clamp forms: non-strict comparisons and a disjunction
 * that contains the subtractive check.
 */
#include "ruby_stub.h"

long clamp_ge_sub(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len >= orig_len - pos) {
    len = orig_len - pos;
  }
  return len;
}

long clamp_le_flipped(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (orig_len - pos <= len) {
    len = orig_len - pos;
  }
  return len;
}

long clamp_or_sub(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len < 0 || len > orig_len - pos) {
    len = orig_len - pos;
  }
  return len;
}
