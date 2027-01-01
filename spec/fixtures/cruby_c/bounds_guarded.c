/*
 * A guarded array element read, in the shape of rb_ary_elt in ruby/ruby
 * array.c: the length is read once, the index is rejected when negative or
 * not below the length, and only then RARRAY_AREF is called.
 */
#include "ruby_stub.h"

VALUE bounds_guarded(VALUE ary, long i) {
  long len = RARRAY_LEN(ary);
  if (i < 0 || len <= i) {
    return 0;
  }
  return RARRAY_AREF(ary, i);
}
