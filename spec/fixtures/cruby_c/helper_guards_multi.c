#include "ruby_stub.h"

/* A statement helper whose guarded parameter follows a flag. */
static void require_string_after(int flags, VALUE v) {
  (void)flags;
  if (!RB_TYPE_P(v, T_STRING)) {
    rb_raise(rb_eTypeError, "not a string");
  }
}

/* A predicate helper whose guarded parameter follows a flag. */
static int is_string_after(int flags, VALUE v) {
  return flags >= 0 && RB_TYPE_P(v, T_STRING);
}

/* A statement helper that guards both parameters on every return. */
static void require_string_pair(VALUE first, VALUE second) {
  if (!RB_TYPE_P(first, T_STRING)) {
    rb_raise(rb_eTypeError, "not a string");
  }
  if (!RB_TYPE_P(second, T_STRING)) {
    rb_raise(rb_eTypeError, "not a string");
  }
}

/* A helper that guards its second parameter on one path only. */
static int maybe_string_after(int flags, VALUE v) {
  (void)flags;
  if (RB_TYPE_P(v, T_STRING)) {
    return 1;
  }
  return 0;
}

long helper_second_param_statement(VALUE v) {
  require_string_after(0, v);
  return RSTRING_LEN(v);
}

long helper_second_param_predicate(VALUE v) {
  if (is_string_after(1, v)) {
    return RSTRING_LEN(v);
  }
  return 0;
}

long helper_two_params(VALUE first, VALUE second) {
  require_string_pair(first, second);
  return RSTRING_LEN(first) + RSTRING_LEN(second);
}

/* A helper that forwards guards through another helper. */
static void require_pair_forwarded(VALUE first, VALUE second) {
  require_string_after(0, first);
  require_string_after(0, second);
}

long helper_forwarded_guards(VALUE first, VALUE second) {
  require_pair_forwarded(first, second);
  return RSTRING_LEN(first) + RSTRING_LEN(second);
}

/* The guard applies to the argument matching the guarded parameter, not to
 * the first argument by default. */
long helper_wrong_argument(VALUE v, VALUE other) {
  require_string_after(0, other);
  return RSTRING_LEN(v);
}

/* A helper guard on one path only stays a cutoff. */
long helper_second_param_unmodelled(VALUE v) {
  if (maybe_string_after(0, v)) {
    return RSTRING_LEN(v);
  }
  return 0;
}
