/*
 * An unguarded array element read: RARRAY_AREF(ary, i) runs without any
 * check that i is non-negative or below the length, so index 0 with an empty
 * array reads past the end.
 */
#include "ruby_stub.h"

VALUE bounds_unguarded(VALUE ary, long i) {
  long len = RARRAY_LEN(ary);
  (void)len;
  return RARRAY_AREF(ary, i);
}
