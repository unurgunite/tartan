/*
 * A runnable miniature of the layouts TARTAN audits, so AddressSanitizer and
 * UndefinedBehaviorSanitizer can show that the checked and unchecked payload
 * accesses really do differ at runtime. `scripts/c_sanitizers.sh` builds it
 * twice: the guarded path must run clean and the unguarded one must be caught.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned long VALUE;

enum ruby_value_type { T_ARRAY = 1, T_STRING = 2 };

struct object {
  int type;
  long length;
  union {
    char *bytes;
    long *items;
  } payload;
};

static struct object *as_object(VALUE value) { return (struct object *)value; }

int rb_type_p(VALUE value, int type) { return as_object(value)->type == type; }

long rarray_len(VALUE value) { return as_object(value)->length; }

char *rstring_ptr(VALUE value) { return as_object(value)->payload.bytes; }

long rarray_entry(VALUE value, long index) { return as_object(value)->payload.items[index]; }

/* The checked shape: the guard proves the payload before it is read. */
long guarded_array_sum(VALUE value)
{
  if (!rb_type_p(value, T_ARRAY)) {
    return -1;
  }
  long total = 0;
  for (long i = 0; i < rarray_len(value); i++) {
    total += rarray_entry(value, i);
  }
  return total;
}

/* The bug shape the audit reports: a length taken from one payload kind is
 * used to walk another, so the read runs past the allocation. */
long unguarded_byte_sum(VALUE value)
{
  long length = rarray_len(value);
  const char *bytes = rstring_ptr(value);
  const long *words = (const long *)bytes;
  long total = 0;
  for (long i = 0; i < length; i++) {
    total += words[i];
  }
  return total;
}

static VALUE make_array(const long *items, long length)
{
  struct object *object = calloc(1, sizeof(struct object));
  object->type = T_ARRAY;
  object->length = length;
  object->payload.items = calloc((size_t)length, sizeof(long));
  memcpy(object->payload.items, items, (size_t)length * sizeof(long));
  return (VALUE)object;
}

static VALUE make_string(const char *text)
{
  struct object *object = calloc(1, sizeof(struct object));
  object->type = T_STRING;
  object->length = (long)strlen(text);
  object->payload.bytes = strdup(text);
  return (VALUE)object;
}

int main(int argc, char **argv)
{
  const long items[] = {1, 2, 3};
  VALUE array = make_array(items, 3);
  VALUE string = make_string("abc");

  long guarded = guarded_array_sum(array);
  printf("guarded=%ld type_of_string=%d\n", guarded, rb_type_p(string, T_STRING));

  if (argc > 1 && strcmp(argv[1], "--unguarded") == 0) {
    printf("unguarded=%ld\n", unguarded_byte_sum(string));
  }

  free(as_object(array)->payload.items);
  free(as_object(array));
  free(as_object(string)->payload.bytes);
  free(as_object(string));
  return 0;
}
