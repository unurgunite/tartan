#ifndef TARTAN_CRUBY_INLINE_STUB_H
#define TARTAN_CRUBY_INLINE_STUB_H

typedef unsigned long VALUE;

static inline long rb_array_len(VALUE v)
{
    return (long)v;
}

#define RARRAY_LEN(v) rb_array_len((VALUE)(v))

static inline VALUE *RARRAY_PTR(VALUE v)
{
    return (VALUE *)v;
}

static inline long RSTRING_LEN(VALUE v)
{
    return (long)v;
}

static inline char *RSTRING_PTR(VALUE v)
{
    return (char *)v;
}

#endif
