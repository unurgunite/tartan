#include "ruby_stub.h"

/* A positive string guard keeps the earlier negative array fact. */
long coexisting_facts(VALUE v) {
  if (RB_TYPE_P(v, T_ARRAY)) {
    return 0;
  }
  if (RB_TYPE_P(v, T_STRING)) {
    return RSTRING_LEN(v);
  }
  return 0;
}

/* A join drops the string fact but keeps the negative array fact both arms
 * carry, so the access after the join is still reported. */
long keeps_negative_fact_across_join(VALUE v, int mode) {
  if (RB_TYPE_P(v, T_ARRAY)) {
    return 0;
  }
  long length = 0;
  if (mode) {
    if (RB_TYPE_P(v, T_STRING)) {
      length = RSTRING_LEN(v);
    }
  }
  return length + RSTRING_LEN(v);
}

/* The false edge of a conjunction does not prove the negated guard: mode may
 * be false while v is still not a string. */
long conjunction_false_edge(VALUE v, int mode) {
  if (!RB_TYPE_P(v, T_STRING) && mode) {
    return 0;
  }
  return RSTRING_LEN(v);
}
