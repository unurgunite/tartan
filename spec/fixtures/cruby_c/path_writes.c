#include "ruby_stub.h"

struct Payload {
  VALUE value;
  VALUE other;
};

static void reset_value(VALUE *slot) {
  *slot = 0;
}

/* Writing through a pointer drops the registered local's fact. */
long pointer_write(VALUE v) {
  if (RB_TYPE_P(v, T_STRING)) {
    VALUE *slot = &v;
    *slot = 0;
    return RSTRING_LEN(v);
  }
  return 0;
}

/* Writing an array element drops guarded facts that may alias the array. */
long array_element_write(VALUE v) {
  if (RB_TYPE_P(v, T_STRING)) {
    VALUE values[2];
    values[0] = 0;
    values[1] = v;
    return RSTRING_LEN(v);
  }
  return 0;
}

/* A write through a struct field conservatively drops all tracked facts. */
long field_write(struct Payload *payload) {
  if (RB_TYPE_P(payload->value, T_STRING)) {
    payload->other = 0;
    return RSTRING_LEN(payload->value);
  }
  return 0;
}

/* A guard on one field does not stand in for another field. */
long field_mismatch(struct Payload *payload) {
  if (RB_TYPE_P(payload->value, T_STRING)) {
    return RSTRING_LEN(payload->other);
  }
  return 0;
}

/* Passing the address of a local may write that local. */
long address_call_write(VALUE v) {
  if (RB_TYPE_P(v, T_STRING)) {
    reset_value(&v);
    return RSTRING_LEN(v);
  }
  return 0;
}

/* Passing a pointer variable may write through it to any tracked local. */
long pointer_call_write(VALUE v) {
  if (RB_TYPE_P(v, T_STRING)) {
    VALUE *slot = &v;
    reset_value(slot);
    return RSTRING_LEN(v);
  }
  return 0;
}

/* A call with only value and literal arguments leaves the guard in force. */
long literal_call_keeps_guard(VALUE v) {
  if (RB_TYPE_P(v, T_STRING)) {
    rb_str_cat(v, "x", 1);
    return RSTRING_LEN(v);
  }
  return 0;
}
