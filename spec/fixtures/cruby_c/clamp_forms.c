/*
 * Equivalent spellings of the slice! length clamp that bound the length the
 * same way as the fixed form in array.c since 004a86462b.  The condition and
 * the stored value may be reordered, folded by a constant, or written with a
 * negative offset, and each form names the same `orig`, `pos` and `len`.
 */
#include "ruby_stub.h"

long clamp_swapped_sub(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (orig_len - pos < len) {
    len = orig_len - pos;
  }
  return len;
}

long clamp_folded(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len + 1 > orig_len - pos + 1) {
    len = orig_len - pos;
  }
  return len;
}

long clamp_negative_offset(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len > orig_len + -pos) {
    len = orig_len - pos;
  }
  return len;
}

long clamp_swapped_negative_offset(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len > -pos + orig_len) {
    len = orig_len - pos;
  }
  return len;
}
