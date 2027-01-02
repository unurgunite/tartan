#include "ruby_stub.h"

/* A forward goto into a label that every incoming path reaches with the same
 * guard keeps the guard at the join. */
long forward_goto_join_keeps_guard(VALUE v, int mode) {
  if (!RB_TYPE_P(v, T_STRING)) {
    return 0;
  }
  if (mode) {
    goto use;
  }
use:
  return (long)RSTRING_LEN(v);
}

/* A forward goto and a fallthrough that disagree on the guard drop it at the
 * join without a cutoff; the access after the label is reported. */
long forward_goto_join_drops_guard(VALUE v, int mode) {
  if (mode) {
    if (!RB_TYPE_P(v, T_STRING)) {
      return 0;
    }
    goto use;
  }
use:
  return (long)RSTRING_LEN(v);
}
