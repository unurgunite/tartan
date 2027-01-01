/*
 * Unguarded reads through RARRAY_PTR and RSTRING_PTR: no check establishes
 * 0 <= i < len before the element is dereferenced.
 */
#include "ruby_stub.h"

VALUE bounds_ptr_unguarded(VALUE ary, long i) {
  long len = RARRAY_LEN(ary);
  (void)len;
  return RARRAY_PTR(ary)[i];
}

VALUE bounds_ptr_offset_unguarded(VALUE ary, long i) {
  long len = RARRAY_LEN(ary);
  (void)len;
  return *(RARRAY_PTR(ary) + i);
}

char bounds_string_unguarded(VALUE str, long i) {
  long len = RSTRING_LEN(str);
  (void)len;
  return RSTRING_PTR(str)[i];
}
