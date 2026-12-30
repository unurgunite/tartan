/*
 * The length clamp of ary_slice_bang_by_rb_ary_splice, adapted from
 * ruby/ruby v4.0.10 array.c, before 004a86462b ("Fix integer overflow in
 * Array#slice!"): the condition adds pos and len, so the sum wraps.
 */
#include "ruby_stub.h"

long slice_clamp_legacy(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len < 0) {
    return -1;
  }
  if (orig_len < pos + len) {
    len = orig_len - pos;
  }
  return len;
}
