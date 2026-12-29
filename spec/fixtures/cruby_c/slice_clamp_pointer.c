/*
 * The shape of rb_str_escape's `if (pend < p + n) n = (int)(pend - p);`:
 * pointer arithmetic that reads like a clamp but has no integer bound.
 */
#include "ruby_stub.h"

long escape_len(const char *p, const char *pend, long n) {
  if (pend < p + n) {
    n = (long)(pend - p);
  }
  return n;
}
