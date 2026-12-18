/*
 * Real CRuby function bodies adapted from Ruby v3_4_5:
 * array.c, string.c, hash.c, numeric.c and vm_insnhelper.c.
 * The surrounding CRuby types and macros live in ruby_stub.h so the audit
 * can parse the subset without the full CRuby build tree.
 */
#include "ruby_stub.h"

long rb_ary_length(VALUE ary)
{
    long len = RARRAY_LEN(ary);
    return LONG2NUM(len);
}

long rb_str_strlen(VALUE str)
{
    return str_strlen(str, NULL);
}

VALUE rb_str_length(VALUE str)
{
    return LONG2NUM(str_strlen(str, NULL));
}

VALUE rb_hash_size(VALUE hash)
{
    return LONG2NUM(RHASH_SIZE(hash));
}

long rb_num2long(VALUE val)
{
  again:
    if (NIL_P(val)) {
        rb_raise(rb_eTypeError, "no implicit conversion from nil to integer");
    }
    if (FIXNUM_P(val)) return FIX2LONG(val);
    if (RB_FLOAT_TYPE_P(val)) {
        return (long)RFLOAT_VALUE(val);
    }
    if (RB_BIGNUM_TYPE_P(val)) {
        return rb_big2long(val);
    }
    val = rb_to_int(val);
    goto again;
}

VALUE vm_check_if_namespace(VALUE klass)
{
    if (!RB_TYPE_P(klass, T_CLASS) && !RB_TYPE_P(klass, T_MODULE)) {
        rb_raise(rb_eTypeError, "not a class/module");
    }
    return klass;
}

long cruby_ary_total(VALUE ary)
{
    long total = 0;
    if (RB_TYPE_P(ary, T_ARRAY)) {
        long i = 0;
        while (i < RARRAY_LEN(ary)) {
            i++;
        }
        total = i;
    }
    return total;
}
