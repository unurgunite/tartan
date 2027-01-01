typedef unsigned long VALUE;

/* Enum constants, like the real ruby_value_type, so the AST names the type a
 * guard checks instead of collapsing it to an integer literal. */
typedef enum ruby_value_type {
  T_ARRAY = 1,
  T_STRING = 2,
  T_CLASS = 3,
  T_MODULE = 4,
  T_HASH = 5
} ruby_value_type;
#define RUBY_T_ARRAY T_ARRAY
#define RUBY_T_STRING T_STRING

#define RB_TYPE_P(v, t) rb_type_p((VALUE)(v), (ruby_value_type)(t))
#define Check_Type(v, t) check_type((VALUE)(v), (ruby_value_type)(t))
#define StringValue(v) check_type((VALUE)(v), T_STRING)
#define RARRAY_LEN(v) rarray_len((VALUE)(v))
#define RARRAY_PTR(v) rarray_ptr((VALUE)(v))
#define RARRAY_AREF(v, i) rarray_aref((VALUE)(v), (long)(i))
#define RSTRING_LEN(v) rstring_len((VALUE)(v))
#define RSTRING_PTR(v) rstring_ptr((VALUE)(v))
#define RSTRING_GETMEM(v, p, l) ((p) = rstring_ptr((VALUE)(v)), (l) = rstring_len((VALUE)(v)))
#define RHASH_SIZE(v) rhash_size((VALUE)(v))
#define LONG2NUM(v) long2num((long)(v))
#define NIL_P(v) ((v) == 0)
#define FIXNUM_P(v) 0
#define FIX2LONG(v) ((long)(v))
#define RB_FLOAT_TYPE_P(v) 0
#define RFLOAT_VALUE(v) 0.0
#define RB_BIGNUM_TYPE_P(v) 0
#define NULL ((void *)0)

extern VALUE rb_eTypeError;

int rb_type_p(VALUE v, ruby_value_type t);
int rb_type(VALUE v);
void rb_check_string_type(VALUE v);
void rb_check_typeddata(VALUE v, const void *t);
void check_type(VALUE v, ruby_value_type t);
void rb_check_type(VALUE v, int t);
long rarray_len(VALUE v);
VALUE *rarray_ptr(VALUE v);
VALUE rarray_aref(VALUE v, long i);
long rstring_len(VALUE v);
char *rstring_ptr(VALUE v);
long rhash_size(VALUE v);
VALUE long2num(long v);
long str_strlen(VALUE str, void *enc);
void rb_raise(VALUE klass, const char *fmt, ...);
long rb_big2long(VALUE v);
VALUE rb_to_int(VALUE v);
VALUE rb_str_new(const char *ptr, long len);
VALUE rb_str_new_cstr(const char *ptr);
VALUE rb_str_dup(VALUE str);
VALUE rb_str_cat(VALUE str, const char *ptr, long len);
VALUE rb_str_encode(VALUE str, VALUE to, int ecflags, VALUE ecopts);
VALUE rb_str_length(VALUE str);
VALUE rb_str_split(VALUE str, const char *sep);

/* Mirrors the shipped Ruby 4.0 headers, where RB_TYPE_P expands through
 * __builtin_constant_p and a ternary. */
#define RB_TYPE_P_CONSTP(v, t)                                                                     \
  (__builtin_constant_p(t) ? rb_type_p((VALUE)(v), (ruby_value_type)(t))                           \
                           : rb_type_p((VALUE)(v), (ruby_value_type)(t)))
