#include "inline_stub.h"

long inline_string_len(VALUE v)
{
    return RSTRING_LEN(v);
}

long inline_array_len(VALUE v)
{
    return RARRAY_LEN(v);
}

char *inline_string_ptr(VALUE v)
{
    return RSTRING_PTR(v);
}

VALUE *inline_array_ptr(VALUE v)
{
    return RARRAY_PTR(v);
}
