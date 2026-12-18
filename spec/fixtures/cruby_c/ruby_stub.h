typedef unsigned long VALUE;
typedef int ruby_value_type;

#define T_ARRAY 1
#define T_STRING 2

#define RB_TYPE_P(v, t) rb_type_p((VALUE)(v), (ruby_value_type)(t))
#define Check_Type(v, t) check_type((VALUE)(v), (ruby_value_type)(t))
#define RARRAY_LEN(v) rarray_len((VALUE)(v))
#define RARRAY_PTR(v) rarray_ptr((VALUE)(v))
#define RSTRING_LEN(v) rstring_len((VALUE)(v))
#define RSTRING_PTR(v) rstring_ptr((VALUE)(v))

int rb_type_p(VALUE v, ruby_value_type t);
void check_type(VALUE v, ruby_value_type t);
long rarray_len(VALUE v);
VALUE *rarray_ptr(VALUE v);
long rstring_len(VALUE v);
char *rstring_ptr(VALUE v);
