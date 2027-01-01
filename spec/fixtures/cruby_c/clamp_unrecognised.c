/*
 * A clamp-shaped statement whose condition is outside the recognised forms:
 * the offset on the right-hand side does not match the stored value.  It is
 * reported as a cutoff with a reason instead of staying silently unproven.
 */
#include "ruby_stub.h"

long clamp_unbalanced(VALUE ary, long pos, long len) {
  const long orig_len = RARRAY_LEN(ary);
  if (len > (orig_len - pos) + 1) {
    len = orig_len - pos;
  }
  return len;
}
