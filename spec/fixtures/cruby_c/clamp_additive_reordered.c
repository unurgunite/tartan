/*
 * The additive clamp written with the comparison's sides swapped:
 * `pos + len > orig_len` is the same condition as `orig_len < pos + len`, so
 * the sum can still wrap and the stored length can exceed `orig_len - pos`.
 */
#include "ruby_stub.h"

long clamp_additive_reordered(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (pos + len > orig_len) {
    len = orig_len - pos;
  }
  return len;
}
