/*
 * Guarded element reads through RARRAY_PTR and RSTRING_PTR, including the
 * pointer-plus-offset form, checked against RARRAY_LEN and RSTRING_LEN.
 */
#include "ruby_stub.h"

VALUE bounds_ptr_guarded(VALUE ary, long i) {
  long len = RARRAY_LEN(ary);
  if (i < 0 || len <= i) {
    return 0;
  }
  return RARRAY_PTR(ary)[i];
}

VALUE bounds_ptr_offset_guarded(VALUE ary, long i) {
  long len = RARRAY_LEN(ary);
  if (i < 0 || len <= i) {
    return 0;
  }
  return *(RARRAY_PTR(ary) + i);
}

char bounds_string_guarded(VALUE str, long i) {
  long len = RSTRING_LEN(str);
  if (i < 0 || len <= i) {
    return 0;
  }
  return RSTRING_PTR(str)[i];
}

char bounds_string_offset_guarded(VALUE str, long i) {
  long len = RSTRING_LEN(str);
  if (i < 0 || len <= i) {
    return 0;
  }
  return *(RSTRING_PTR(str) + i);
}
