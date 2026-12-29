/*
 * The length clamp of ary_slice_bang_by_rb_ary_splice, adapted from
 * ruby/ruby v4.1.0 array.c.  The condition is the fixed form from
 * 004a86462b ("Fix integer overflow in Array#slice!"): it subtracts the
 * already-bounded pos instead of adding pos and len.
 */
#include "ruby_stub.h"

long slice_clamp(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len < 0) {
    return -1;
  }
  if (len > orig_len - pos) {
    len = orig_len - pos;
  }
  return len;
}
