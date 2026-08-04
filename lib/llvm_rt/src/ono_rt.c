#include "ono_rt.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <unistd.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <stdint.h>
#include <time.h>

extern char **environ;

#define ONO_STR_MAGIC 0x4F4E4F535452314Bull /* "ONOSTR1K" */
typedef enum {
  ONO_STR_FLAT,
  ONO_STR_CONCAT,
  ONO_STR_SLICE,
} OnoStrKind;
typedef struct OnoStr {
  uint64_t magic;
  size_t len;
  OnoStrKind kind;
  /* Lazily populated for concat and slice nodes. Always NUL-terminated. */
  char *flat;
  struct OnoStr *left;
  struct OnoStr *right;
  struct OnoStr *intern_next;
  size_t offset;
} OnoStr;
OnoVal ono_rt_eq(OnoVal a, OnoVal b);
typedef struct OnoBox {
  OnoVal inner;
  struct OnoBox *cache_next;
} OnoBox;
typedef enum {
  ONO_LIST_ARRAY,
  ONO_LIST_PREPEND,
  ONO_LIST_APPEND,
  ONO_LIST_SLICE,
} OnoListKind;
typedef struct OnoList {
  int64_t len;
  struct OnoList *base;
  /* Variants need exactly one payload. Once a persistent node is flattened,
   * it becomes ARRAY in place and the union holds the flat cache. */
  union {
    OnoVal *items;
    OnoVal item;
    int64_t offset;
  };
  OnoListKind kind;
} OnoList;
typedef struct OnoRecSchema {
  char *name;
  int64_t n;
  char **keys;
  size_t instances;
  struct OnoRecSchema *next;
} OnoRecSchema;
typedef struct {
  OnoRecSchema *schema;
  /* Values are co-allocated directly after the schema pointer. */
  OnoVal vals[];
} OnoRec;
typedef struct OnoAdt0Cache {
  OnoRecSchema *schema;
  OnoVal value;
  struct OnoAdt0Cache *next;
} OnoAdt0Cache;

/*
 * Ono values currently have process lifetime. Until the LLVM backend gains
 * tracing collection or ownership-aware destruction, bound that arena so a
 * compiler bug fails loudly instead of forcing the host into swap death.
 *
 * ONO_MAX_HEAP_BYTES is deliberately parsed and validated here, at the runtime
 * boundary. The default is 384 MiB; set it explicitly for larger workloads.
 */
static size_t ono_heap_used = 0;
static size_t ono_heap_limit = 0;
static bool ono_heap_configured = false;
static size_t ono_string_nodes = 0;
static size_t ono_string_flat_bytes = 0;
static size_t ono_list_nodes = 0;
static size_t ono_list_array_nodes = 0;
static size_t ono_list_prepend_nodes = 0;
static size_t ono_list_append_nodes = 0;
static size_t ono_list_slice_nodes = 0;
static size_t ono_list_flat_bytes = 0;
static size_t ono_box_nodes = 0;
static size_t ono_record_nodes = 0;
static size_t ono_function_nodes = 0;
static OnoBox *ono_box_cache[1048576];
static OnoStr *ono_string_intern_cache[262144];
static OnoRecSchema *ono_record_schema_cache[65536];
static OnoAdt0Cache *ono_adt0_cache[4096];

static void ono_heap_report(void) {
  fprintf(stderr,
          "ono runtime: heap used=%zu limit=%zu strings=%zu flat-string-bytes=%zu "
          "lists=%zu flat-list-bytes=%zu boxes=%zu records=%zu functions=%zu\n",
          ono_heap_used, ono_heap_limit, ono_string_nodes, ono_string_flat_bytes,
          ono_list_nodes, ono_list_flat_bytes, ono_box_nodes, ono_record_nodes,
          ono_function_nodes);
  fprintf(stderr,
          "ono runtime: list nodes: arrays=%zu prepends=%zu appends=%zu slices=%zu\n",
          ono_list_array_nodes, ono_list_prepend_nodes, ono_list_append_nodes,
          ono_list_slice_nodes);
  for (size_t bucket = 0; bucket < 65536; bucket++) {
    for (OnoRecSchema *schema = ono_record_schema_cache[bucket]; schema;
         schema = schema->next) {
      if (schema->instances >= 10000) {
        fprintf(stderr, "ono runtime: record schema %s/%lld=%zu\n",
                schema->name, (long long)schema->n, schema->instances);
      }
    }
  }
}

static void ono_heap_configure(void) {
  if (ono_heap_configured) return;
  ono_heap_configured = true;
  ono_heap_limit = 384u * 1024u * 1024u;
  const char *stats = getenv("ONO_HEAP_STATS");
  if (stats && strcmp(stats, "1") == 0) atexit(ono_heap_report);
  const char *raw = getenv("ONO_MAX_HEAP_BYTES");
  if (!raw || !*raw) return;
  char *end = NULL;
  unsigned long long parsed = strtoull(raw, &end, 10);
  if (!end || *end != '\0' || parsed == 0 || parsed > SIZE_MAX) {
    fprintf(stderr,
            "ono runtime: invalid ONO_MAX_HEAP_BYTES `%s` (expected positive integer)\n",
            raw);
    fflush(stderr);
    _Exit(70);
  }
  ono_heap_limit = (size_t)parsed;
}

static void ono_heap_reserve(size_t bytes) {
  ono_heap_configure();
  if (bytes > ono_heap_limit - ono_heap_used) {
    fprintf(stderr,
            "ono runtime: heap limit exceeded (used=%zu request=%zu limit=%zu); "
            "possible non-progress loop, or set ONO_MAX_HEAP_BYTES explicitly\n"
            "ono runtime: allocations: strings=%zu flat-string-bytes=%zu "
            "lists=%zu flat-list-bytes=%zu boxes=%zu records=%zu functions=%zu\n",
            ono_heap_used, bytes, ono_heap_limit, ono_string_nodes,
            ono_string_flat_bytes, ono_list_nodes, ono_list_flat_bytes,
            ono_box_nodes, ono_record_nodes, ono_function_nodes);
    fprintf(stderr,
            "ono runtime: list nodes: arrays=%zu prepends=%zu appends=%zu slices=%zu\n",
            ono_list_array_nodes, ono_list_prepend_nodes,
            ono_list_append_nodes, ono_list_slice_nodes);
    fflush(stderr);
    _Exit(70);
  }
  ono_heap_used += bytes;
}

static void *ono_heap_malloc(size_t bytes) {
  if (bytes == 0) bytes = 1;
  ono_heap_reserve(bytes);
  void *p = malloc(bytes);
  if (!p) abort();
  return p;
}

static void *ono_heap_calloc(size_t count, size_t bytes) {
  if (count != 0 && bytes > SIZE_MAX / count) {
    fprintf(stderr, "ono runtime: heap allocation size overflow\n");
    fflush(stderr);
    _Exit(70);
  }
  size_t total = count * bytes;
  if (total == 0) total = 1;
  ono_heap_reserve(total);
  void *p = calloc(1, total);
  if (!p) abort();
  return p;
}

static char *ono_heap_strdup(const char *s) {
  const char *value = s ? s : "";
  size_t bytes = strlen(value) + 1;
  char *copy = ono_heap_malloc(bytes);
  memcpy(copy, value, bytes);
  return copy;
}

static uint64_t ono_hash_text(uint64_t hash, const char *text) {
  const unsigned char *bytes = (const unsigned char *)(text ? text : "");
  while (*bytes) {
    hash ^= (uint64_t)*bytes++;
    hash *= UINT64_C(1099511628211);
  }
  return hash;
}

/*
 * Generated records repeat a small set of schemas millions of times while
 * compiling Ono itself. Intern names and field-name arrays once per schema;
 * record instances then own only their changing values. Schema strings are
 * copied into the bounded heap, so callers may safely pass stack-backed key
 * arrays or temporary JSON key strings.
 */
static OnoRecSchema *ono_record_schema(const char *name, const char **keys,
                                       int64_t n) {
  if (n < 0 || (uint64_t)n > SIZE_MAX / sizeof(char *)) {
    fprintf(stderr, "ono runtime: invalid record field count\n");
    fflush(stderr);
    _Exit(70);
  }
  uint64_t hash = ono_hash_text(UINT64_C(1469598103934665603), name);
  hash ^= (uint64_t)n;
  hash *= UINT64_C(1099511628211);
  for (int64_t i = 0; i < n; i++) {
    hash = ono_hash_text(hash, keys && keys[i] ? keys[i] : "");
    hash ^= UINT64_C(0xff);
    hash *= UINT64_C(1099511628211);
  }
  size_t bucket = (size_t)(hash & 65535);
  for (OnoRecSchema *schema = ono_record_schema_cache[bucket]; schema;
       schema = schema->next) {
    if (schema->n != n || strcmp(schema->name, name ? name : "") != 0) {
      continue;
    }
    bool equal = true;
    for (int64_t i = 0; i < n; i++) {
      const char *key = keys && keys[i] ? keys[i] : "";
      if (strcmp(schema->keys[i], key) != 0) {
        equal = false;
        break;
      }
    }
    if (equal) return schema;
  }
  OnoRecSchema *schema = ono_heap_calloc(1, sizeof(OnoRecSchema));
  schema->name = ono_heap_strdup(name ? name : "");
  schema->n = n;
  if (n > 0) {
    schema->keys = ono_heap_calloc((size_t)n, sizeof(char *));
    for (int64_t i = 0; i < n; i++) {
      schema->keys[i] = ono_heap_strdup(keys && keys[i] ? keys[i] : "");
    }
  }
  schema->next = ono_record_schema_cache[bucket];
  ono_record_schema_cache[bucket] = schema;
  return schema;
}

static OnoRec *ono_record_new(const char *name, const char **keys,
                              const OnoVal *vals, int64_t n) {
  OnoRecSchema *schema = ono_record_schema(name, keys, n);
  if ((uint64_t)n > (SIZE_MAX - sizeof(OnoRec)) / sizeof(OnoVal)) {
    fprintf(stderr, "ono runtime: record allocation size overflow\n");
    fflush(stderr);
    _Exit(70);
  }
  size_t bytes = sizeof(OnoRec) + (size_t)n * sizeof(OnoVal);
  OnoRec *record = ono_heap_calloc(1, bytes);
  ono_record_nodes++;
  schema->instances++;
  record->schema = schema;
  if (n > 0 && vals) {
    memcpy(record->vals, vals, (size_t)n * sizeof(OnoVal));
  }
  return record;
}

static char ono_empty_chars[] = "";
static OnoStr ono_empty_string = {
  .magic = ONO_STR_MAGIC,
  .len = 0,
  .kind = ONO_STR_FLAT,
  .flat = ono_empty_chars,
  .left = NULL,
  .right = NULL,
  .intern_next = NULL,
  .offset = 0,
};
static OnoStr ono_char_strings[256];
static char ono_char_chars[256][2];
static bool ono_char_strings_initialized = false;

static void ono_char_strings_initialize(void) {
  if (ono_char_strings_initialized) return;
  for (size_t i = 0; i < 256; i++) {
    ono_char_chars[i][0] = (char)i;
    ono_char_chars[i][1] = '\0';
    ono_char_strings[i] = (OnoStr){
      .magic = ONO_STR_MAGIC,
      .len = 1,
      .kind = ONO_STR_FLAT,
      .flat = ono_char_chars[i],
      .left = NULL,
      .right = NULL,
      .intern_next = NULL,
      .offset = 0,
    };
  }
  ono_char_strings_initialized = true;
}

static OnoVal ono_string_value(OnoStr *string) {
  return (OnoVal){ONO_TAG_STR, (int64_t)(uintptr_t)string};
}

static OnoStr *ono_string_new(OnoStrKind kind, size_t len) {
  if (len > INT64_MAX) {
    fprintf(stderr, "ono runtime: string length overflow\n");
    fflush(stderr);
    _Exit(70);
  }
  OnoStr *string = ono_heap_calloc(1, sizeof(OnoStr));
  ono_string_nodes++;
  string->magic = ONO_STR_MAGIC;
  string->len = len;
  string->kind = kind;
  return string;
}

typedef struct {
  OnoStr *string;
  size_t offset;
  size_t count;
  size_t destination_offset;
} OnoStringFillTask;

static void ono_string_fill_push(OnoStringFillTask **tasks, size_t *count,
                                 size_t *capacity, OnoStringFillTask task) {
  if (task.count == 0) return;
  if (*count == *capacity) {
    if (*capacity > SIZE_MAX / 2 / sizeof(OnoStringFillTask)) abort();
    size_t next_capacity = *capacity == 0 ? 64 : *capacity * 2;
    void *next = realloc(*tasks, next_capacity * sizeof(OnoStringFillTask));
    if (!next) abort();
    *tasks = next;
    *capacity = next_capacity;
  }
  (*tasks)[*count] = task;
  (*count)++;
}

/* Iterative so flattening a long left-associated compiler output cannot
 * exhaust the C stack. The temporary task stack is released after flattening.
 */
static void ono_string_fill(OnoStr *root, char *destination) {
  OnoStringFillTask *tasks = NULL;
  size_t task_count = 0;
  size_t task_capacity = 0;
  ono_string_fill_push(&tasks, &task_count, &task_capacity,
                       (OnoStringFillTask){root, 0, root->len, 0});
  while (task_count > 0) {
    OnoStringFillTask task = tasks[--task_count];
    OnoStr *string = task.string;
    if (!string || string->magic != ONO_STR_MAGIC ||
        task.offset > string->len || task.count > string->len - task.offset) {
      free(tasks);
      fprintf(stderr, "ono runtime: invalid persistent string range\n");
      fflush(stderr);
      _Exit(70);
    }
    if (string->flat) {
      memcpy(destination + task.destination_offset,
             string->flat + task.offset, task.count);
      continue;
    }
    if (string->kind == ONO_STR_SLICE) {
      task.offset += string->offset;
      task.string = string->left;
      ono_string_fill_push(&tasks, &task_count, &task_capacity, task);
      continue;
    }
    if (string->kind == ONO_STR_CONCAT) {
      size_t left_len = string->left ? string->left->len : 0;
      size_t end = task.offset + task.count;
      if (end > left_len) {
        size_t right_offset = task.offset > left_len
            ? task.offset - left_len
            : 0;
        size_t right_count = end - (task.offset > left_len
            ? task.offset
            : left_len);
        size_t right_destination = task.destination_offset +
            (task.offset < left_len ? left_len - task.offset : 0);
        ono_string_fill_push(
            &tasks, &task_count, &task_capacity,
            (OnoStringFillTask){string->right, right_offset, right_count,
                                right_destination});
      }
      if (task.offset < left_len) {
        size_t left_count = task.count;
        if (left_count > left_len - task.offset) {
          left_count = left_len - task.offset;
        }
        ono_string_fill_push(
            &tasks, &task_count, &task_capacity,
            (OnoStringFillTask){string->left, task.offset, left_count,
                                task.destination_offset});
      }
      continue;
    }
    free(tasks);
    fprintf(stderr, "ono runtime: flat string has no storage\n");
    fflush(stderr);
    _Exit(70);
  }
  free(tasks);
}

static char *ono_string_materialize(OnoStr *string) {
  if (!string) return ono_empty_chars;
  if (string->flat) return string->flat;
  char *flat = ono_heap_malloc(string->len + 1);
  ono_string_flat_bytes += string->len + 1;
  ono_string_fill(string, flat);
  flat[string->len] = '\0';
  string->flat = flat;
  return flat;
}

static OnoList ono_empty_list = {
  .len = 0,
  .base = NULL,
  .items = NULL,
  .kind = ONO_LIST_ARRAY,
};

/* List suffixes are represented directly in OnoVal.tag: low 8 bits identify
 * the value as a list and the remaining bits store the logical start offset.
 * Recursive `[head, ...tail]` traversal therefore allocates no heap object.
 * Other runtime tags all fit below 256, so the representation is disjoint. */
#define ONO_LIST_TAG_BITS 8
#define ONO_LIST_TAG_MASK ((int64_t)0xff)

#ifndef ONO_OFFSET_LIST_VIEWS
#define ONO_OFFSET_LIST_VIEWS 1
#endif

static bool ono_val_is_list(OnoVal value) {
#if ONO_OFFSET_LIST_VIEWS
  return (value.tag & ONO_LIST_TAG_MASK) == ONO_TAG_LIST && value.tag >= 0;
#else
  return value.tag == ONO_TAG_LIST;
#endif
}

static int64_t ono_list_value_offset(OnoVal value) {
#if ONO_OFFSET_LIST_VIEWS
  return ono_val_is_list(value) ? value.tag >> ONO_LIST_TAG_BITS : 0;
#else
  (void)value;
  return 0;
#endif
}

#if ONO_OFFSET_LIST_VIEWS
static OnoVal ono_list_value_at(OnoList *list, int64_t offset) {
  if (!list || list->len == 0 || offset >= list->len) {
    return (OnoVal){ONO_TAG_LIST, (int64_t)(uintptr_t)&ono_empty_list};
  }
  if (offset < 0 || offset > (INT64_MAX >> ONO_LIST_TAG_BITS)) {
    ono_panic("list offset overflow");
  }
  return (OnoVal){ONO_TAG_LIST | (offset << ONO_LIST_TAG_BITS),
                  (int64_t)(uintptr_t)list};
}
#endif

static OnoVal ono_list_value(OnoList *list) {
  return (OnoVal){ONO_TAG_LIST, (int64_t)(uintptr_t)list};
}

static OnoList *ono_list_new(OnoListKind kind, int64_t len) {
  if (len < 0) {
    fprintf(stderr, "ono runtime: negative list length\n");
    fflush(stderr);
    _Exit(70);
  }
  OnoList *list = ono_heap_calloc(1, sizeof(OnoList));
  ono_list_nodes++;
  if (kind == ONO_LIST_ARRAY) ono_list_array_nodes++;
  else if (kind == ONO_LIST_PREPEND) ono_list_prepend_nodes++;
  else if (kind == ONO_LIST_APPEND) ono_list_append_nodes++;
  else if (kind == ONO_LIST_SLICE) ono_list_slice_nodes++;
  list->len = len;
  list->kind = kind;
  return list;
}

static OnoList *ono_list_new_array(int64_t len) {
  if (len == 0) return &ono_empty_list;
  OnoList *list = ono_list_new(ONO_LIST_ARRAY, len);
  list->items = ono_heap_calloc((size_t)len, sizeof(OnoVal));
  ono_list_flat_bytes += (size_t)len * sizeof(OnoVal);
  return list;
}

/*
 * Copy a logical range without recursively materializing each parent. List
 * nodes have one base, so this walk remains iterative even for very long
 * prepend chains created by lexers and parsers.
 */
static void ono_list_fill(OnoList *list, int64_t offset, int64_t count,
                          OnoVal *destination) {
  int64_t destination_offset = 0;
  while (count > 0) {
    if (!list || offset < 0 || count > list->len - offset) {
      fprintf(stderr, "ono runtime: invalid persistent list range\n");
      fflush(stderr);
      _Exit(70);
    }
    if (list->kind == ONO_LIST_ARRAY) {
      if (!list->items) {
        fprintf(stderr, "ono runtime: list array has no storage\n");
        fflush(stderr);
        _Exit(70);
      }
      memcpy(destination + destination_offset, list->items + offset,
             sizeof(OnoVal) * (size_t)count);
      return;
    }
    switch (list->kind) {
      case ONO_LIST_ARRAY:
        abort(); /* handled above */
      case ONO_LIST_PREPEND:
        if (offset == 0) {
          destination[destination_offset] = list->item;
          destination_offset++;
          count--;
        } else {
          offset--;
        }
        list = list->base;
        break;
      case ONO_LIST_APPEND: {
        int64_t base_len = list->len - 1;
        if (offset + count > base_len) {
          destination[destination_offset + base_len - offset] = list->item;
          count = base_len - offset;
        }
        list = list->base;
        break;
      }
      case ONO_LIST_SLICE:
        offset += list->offset;
        list = list->base;
        break;
    }
  }
}

static OnoVal *ono_list_materialize(OnoList *list) {
  if (!list || list->len == 0) return NULL;
  if (list->kind == ONO_LIST_ARRAY) return list->items;
  OnoVal *items = ono_heap_calloc((size_t)list->len, sizeof(OnoVal));
  ono_list_flat_bytes += (size_t)list->len * sizeof(OnoVal);
  ono_list_fill(list, 0, list->len, items);
  list->kind = ONO_LIST_ARRAY;
  list->base = NULL;
  list->items = items;
  return items;
}

OnoVal ono_v_unit(void) { return (OnoVal){ONO_TAG_UNIT, 0}; }
OnoVal ono_v_int(int64_t n) { return (OnoVal){ONO_TAG_INT, n}; }
OnoVal ono_v_bool(bool b) { return (OnoVal){ONO_TAG_BOOL, b ? 1 : 0}; }
OnoVal ono_v_none(void) { return (OnoVal){ONO_TAG_NONE, 0}; }

static int64_t float_to_bits(double d) {
  union { double d; int64_t i; } u;
  u.d = d;
  return u.i;
}
static double bits_to_float(int64_t i) {
  union { double d; int64_t i; } u;
  u.i = i;
  return u.d;
}
OnoVal ono_v_float(double d) { return (OnoVal){ONO_TAG_FLOAT, float_to_bits(d)}; }
OnoVal ono_v_float_bits(int64_t bits) { return (OnoVal){ONO_TAG_FLOAT, bits}; }
OnoVal ono_v_float_from_str(const char *s, int64_t len) {
  if (!s || len <= 0) return ono_v_float(0.0);
  /* NUL-terminate a copy — lexemes are not always C strings in IR. */
  char *buf = malloc((size_t)len + 1);
  if (!buf) abort();
  memcpy(buf, s, (size_t)len);
  buf[len] = 0;
  char *end = NULL;
  double d = strtod(buf, &end);
  free(buf);
  if (end == buf) return ono_v_float(0.0);
  return ono_v_float(d);
}
double ono_as_float(OnoVal v) {
  if (v.tag == ONO_TAG_FLOAT) return bits_to_float(v.payload);
  if (v.tag == ONO_TAG_INT) return (double)v.payload;
  return 0.0;
}

OnoVal ono_v_str(const char *s, int64_t len) {
  if (len < 0) len = 0;
  size_t n = (size_t)len;
  if (n == 0) return ono_string_value(&ono_empty_string);
  if (n == 1 && s) {
    ono_char_strings_initialize();
    return ono_string_value(&ono_char_strings[(unsigned char)s[0]]);
  }
  size_t intern_bucket = 0;
  if (s && n <= 256) {
    uint64_t hash = UINT64_C(1469598103934665603);
    for (size_t i = 0; i < n; i++) {
      hash ^= (unsigned char)s[i];
      hash *= UINT64_C(1099511628211);
    }
    intern_bucket = (size_t)(hash & 262143);
    for (OnoStr *cached = ono_string_intern_cache[intern_bucket]; cached;
         cached = cached->intern_next) {
      if (cached->len == n && memcmp(cached->flat, s, n) == 0) {
        return ono_string_value(cached);
      }
    }
  }
  OnoStr *string = ono_string_new(ONO_STR_FLAT, n);
  string->flat = ono_heap_malloc(n + 1);
  ono_string_flat_bytes += n + 1;
  if (s) memcpy(string->flat, s, n);
  else memset(string->flat, 0, n);
  string->flat[n] = '\0';
  if (s && n <= 256) {
    string->intern_next = ono_string_intern_cache[intern_bucket];
    ono_string_intern_cache[intern_bucket] = string;
  }
  return ono_string_value(string);
}

static OnoVal box_inner(int64_t tag, OnoVal inner) {
  uint64_t hash = (uint64_t)inner.tag * UINT64_C(0x9e3779b97f4a7c15);
  hash ^= (uint64_t)inner.payload + UINT64_C(0x9e3779b97f4a7c15) +
      (hash << 6) + (hash >> 2);
  size_t bucket = (size_t)(hash & 1048575);
  for (OnoBox *cached = ono_box_cache[bucket]; cached;
       cached = cached->cache_next) {
    if (cached->inner.tag == inner.tag &&
        cached->inner.payload == inner.payload) {
      /* The box stores only the immutable inner value and is tag-independent. */
      return (OnoVal){tag, (int64_t)(uintptr_t)cached};
    }
  }
  OnoBox *b = ono_heap_malloc(sizeof(OnoBox));
  ono_box_nodes++;
  b->inner = inner;
  b->cache_next = ono_box_cache[bucket];
  ono_box_cache[bucket] = b;
  return (OnoVal){tag, (int64_t)(uintptr_t)b};
}
OnoVal ono_v_some(OnoVal inner) { return box_inner(ONO_TAG_SOME, inner); }
OnoVal ono_v_ok(OnoVal inner) { return box_inner(ONO_TAG_OK, inner); }
OnoVal ono_v_err(OnoVal inner) { return box_inner(ONO_TAG_ERR, inner); }

bool ono_option_is_some(OnoVal value) { return value.tag == ONO_TAG_SOME; }

OnoVal ono_option_unwrap(OnoVal value) {
  if (value.tag != ONO_TAG_SOME) ono_panic("Option unwrap requires Some");
  OnoBox *box = (OnoBox *)(uintptr_t)value.payload;
  if (!box) ono_panic("Some contains an invalid payload");
  return box->inner;
}

OnoVal ono_option_flatten(OnoVal value) {
  if (value.tag == ONO_TAG_SOME || value.tag == ONO_TAG_NONE) return value;
  return ono_v_some(value);
}

OnoVal ono_v_list(OnoVal *items, int64_t n) {
  if (n < 0) n = 0;
  OnoList *list = ono_list_new_array(n);
  if (n > 0 && items) memcpy(list->items, items, sizeof(OnoVal) * (size_t)n);
  return ono_list_value(list);
}

OnoVal ono_v_adt0(const char *name) {
  /* Every nullary ADT is immutable, so intern all of them—not just the core
   * seven. Lexer token constructors account for a large fraction of compiler
   * allocations when these are recreated for every punctuation token. */
  OnoRecSchema *schema = ono_record_schema(name ? name : "", NULL, 0);
  uint64_t hash = ono_hash_text(UINT64_C(1469598103934665603), schema->name);
  size_t bucket = (size_t)(hash & 4095);
  for (OnoAdt0Cache *entry = ono_adt0_cache[bucket]; entry;
       entry = entry->next) {
    if (entry->schema == schema) return entry->value;
  }
  OnoRec *record = ono_record_new(schema->name, NULL, NULL, 0);
  OnoAdt0Cache *entry = ono_heap_malloc(sizeof(OnoAdt0Cache));
  entry->schema = schema;
  entry->value = (OnoVal){ONO_TAG_ADT, (int64_t)(uintptr_t)record};
  entry->next = ono_adt0_cache[bucket];
  ono_adt0_cache[bucket] = entry;
  return entry->value;
}

/* Iterative line/col (1-based) — avoids deep Ono recursion on large offsets. */
OnoVal ono_line_col(OnoVal source, OnoVal offset) {
  const char *p = ono_as_cstr(source);
  int64_t off = ono_as_int(offset);
  int64_t len = ono_string_len(source);
  if (off < 0) off = 0;
  if (off > len) off = len;
  int64_t line = 1, col = 1;
  for (int64_t i = 0; i < off; i++) {
    if (p[i] == '\n') { line++; col = 1; }
    else col++;
  }
  const char *keys[2] = {"line", "col"};
  OnoVal vals[2] = { ono_v_int(line), ono_v_int(col) };
  return ono_v_rec("LineCol", keys, vals, 2);
}

OnoVal ono_v_adt1(const char *name, OnoVal a0) {
  const char *keys[1] = {"value"};
  OnoVal vals[1] = {a0};
  OnoRec *r = ono_record_new(name ? name : "", keys, vals, 1);
  return (OnoVal){ONO_TAG_ADT, (int64_t)(uintptr_t)r};
}

typedef struct {
  void *code;
  int64_t arity;
  OnoVal env; /* list of captured values; empty list if non-capturing */
} OnoFnBox;

OnoVal ono_v_fn_env(void *code, int64_t arity, OnoVal env) {
  OnoFnBox *b = ono_heap_malloc(sizeof(OnoFnBox));
  ono_function_nodes++;
  b->code = code;
  b->arity = arity;
  b->env = env;
  return (OnoVal){ONO_TAG_FN, (int64_t)(uintptr_t)b};
}

OnoVal ono_v_fn(void *code, int64_t arity) {
  return ono_v_fn_env(code, arity, ono_v_list(NULL, 0));
}

/* Code always takes env as first argument, then user args (arity = user count). */

OnoVal ono_apply1(OnoVal fn, OnoVal a0) {
  if (fn.tag != ONO_TAG_FN) {
    fprintf(stderr, "ono panic: apply1 on non-function\n");
    abort();
  }
  OnoFnBox *b = (OnoFnBox *)(uintptr_t)fn.payload;
  if (!b || !b->code || b->arity != 1) {
    fprintf(stderr, "ono panic: apply1 arity mismatch\n");
    abort();
  }
  OnoVal (*f)(OnoVal, OnoVal) = (OnoVal(*)(OnoVal, OnoVal))b->code;
  return f(b->env, a0);
}

OnoVal ono_apply2(OnoVal fn, OnoVal a0, OnoVal a1) {
  if (fn.tag != ONO_TAG_FN) {
    fprintf(stderr, "ono panic: apply2 on non-function\n");
    abort();
  }
  OnoFnBox *b = (OnoFnBox *)(uintptr_t)fn.payload;
  if (!b || !b->code || b->arity != 2) {
    fprintf(stderr, "ono panic: apply2 arity mismatch\n");
    abort();
  }
  OnoVal (*f)(OnoVal, OnoVal, OnoVal) = (OnoVal(*)(OnoVal, OnoVal, OnoVal))b->code;
  return f(b->env, a0, a1);
}

OnoVal ono_apply3(OnoVal fn, OnoVal a0, OnoVal a1, OnoVal a2) {
  if (fn.tag != ONO_TAG_FN) {
    fprintf(stderr, "ono panic: apply3 on non-function\n");
    abort();
  }
  OnoFnBox *b = (OnoFnBox *)(uintptr_t)fn.payload;
  if (!b || !b->code || b->arity != 3) {
    fprintf(stderr, "ono panic: apply3 arity mismatch\n");
    abort();
  }
  OnoVal (*f)(OnoVal, OnoVal, OnoVal, OnoVal) =
      (OnoVal(*)(OnoVal, OnoVal, OnoVal, OnoVal))b->code;
  return f(b->env, a0, a1, a2);
}

OnoVal ono_v_rec(const char *name, const char **keys, OnoVal *vals, int64_t n) {
  OnoRec *r = ono_record_new(name ? name : "", keys, vals, n);
  return (OnoVal){ONO_TAG_REC, (int64_t)(uintptr_t)r};
}

int64_t ono_as_int(OnoVal v) {
  if (v.tag == ONO_TAG_INT || v.tag == ONO_TAG_BOOL) return v.payload;
  return 0;
}
bool ono_as_bool(OnoVal v) {
  if (v.tag == ONO_TAG_BOOL || v.tag == ONO_TAG_INT) return v.payload != 0;
  if (v.tag == ONO_TAG_NONE || v.tag == ONO_TAG_UNIT) return false;
  return true;
}
const char *ono_as_cstr(OnoVal v) {
  if (v.tag != ONO_TAG_STR) return "";
  OnoStr *h = (OnoStr *)(uintptr_t)v.payload;
  if (!h) return "";
  if (h->magic != ONO_STR_MAGIC) {
    fprintf(stderr, "ono_as_cstr: bad magic %llx len=%zu\n",
            (unsigned long long)h->magic, h->len);
    abort();
  }
  return ono_string_materialize(h);
}
int64_t ono_string_len(OnoVal v) {
  if (v.tag != ONO_TAG_STR) return 0;
  OnoStr *h = (OnoStr *)(uintptr_t)v.payload;
  if (!h) return 0;
  if (h->magic != ONO_STR_MAGIC) {
    fprintf(stderr, "ono_string_len: bad magic %llx (payload may be wrong type)\n",
            (unsigned long long)h->magic);
    abort();
  }
  return (int64_t)h->len;
}

/* Code-point length (ASCII-fast; multi-byte UTF-8 counts code units for bootstrap). */
OnoVal ono_string_length(OnoVal s) {
  return ono_v_int(ono_string_len(s));
}
OnoVal ono_string_utf16Length(OnoVal s) {
  const unsigned char *bytes = (const unsigned char *)ono_as_cstr(s);
  int64_t length = ono_string_len(s);
  int64_t units = 0;
  for (int64_t i = 0; i < length;) {
    unsigned char lead = bytes[i];
    uint32_t codepoint = lead;
    int64_t width = 1;
    if ((lead & 0xE0u) == 0xC0u && i + 1 < length) {
      codepoint = ((uint32_t)(lead & 0x1Fu) << 6) | (uint32_t)(bytes[i + 1] & 0x3Fu);
      width = 2;
    } else if ((lead & 0xF0u) == 0xE0u && i + 2 < length) {
      codepoint = ((uint32_t)(lead & 0x0Fu) << 12)
        | ((uint32_t)(bytes[i + 1] & 0x3Fu) << 6) | (uint32_t)(bytes[i + 2] & 0x3Fu);
      width = 3;
    } else if ((lead & 0xF8u) == 0xF0u && i + 3 < length) {
      codepoint = ((uint32_t)(lead & 0x07u) << 18)
        | ((uint32_t)(bytes[i + 1] & 0x3Fu) << 12)
        | ((uint32_t)(bytes[i + 2] & 0x3Fu) << 6) | (uint32_t)(bytes[i + 3] & 0x3Fu);
      width = 4;
    }
    if (units > INT64_MAX - (codepoint > 0xFFFFu ? 2 : 1)) {
      ono_panic("UTF-16 length overflow");
    }
    units += codepoint > 0xFFFFu ? 2 : 1;
    i += width;
  }
  return ono_v_int(units);
}
OnoVal ono_string_utf8ByteLength(OnoVal s) {
  return ono_v_int(ono_string_len(s));
}
OnoVal ono_string_firstUtf8Byte(OnoVal s) {
  int64_t length = ono_string_len(s);
  if (length == 0) {
    return ono_v_int(-1);
  }
  const unsigned char *bytes = (const unsigned char *)ono_as_cstr(s);
  return ono_v_int((int64_t)bytes[0]);
}
OnoVal ono_string_fromCodePoint(OnoVal codepoint) {
  int64_t raw = ono_as_int(codepoint);
  if (raw < 0 || raw > 0x10ffff || (raw >= 0xd800 && raw <= 0xdfff)) {
    ono_panic("String code point must be a Unicode scalar value");
  }
  uint32_t cp = (uint32_t)raw;
  char bytes[4];
  int64_t length = 0;
  if (cp <= 0x7f) {
    bytes[0] = (char)cp;
    length = 1;
  } else if (cp <= 0x7ff) {
    bytes[0] = (char)(0xc0u | (cp >> 6));
    bytes[1] = (char)(0x80u | (cp & 0x3fu));
    length = 2;
  } else if (cp <= 0xffff) {
    bytes[0] = (char)(0xe0u | (cp >> 12));
    bytes[1] = (char)(0x80u | ((cp >> 6) & 0x3fu));
    bytes[2] = (char)(0x80u | (cp & 0x3fu));
    length = 3;
  } else {
    bytes[0] = (char)(0xf0u | (cp >> 18));
    bytes[1] = (char)(0x80u | ((cp >> 12) & 0x3fu));
    bytes[2] = (char)(0x80u | ((cp >> 6) & 0x3fu));
    bytes[3] = (char)(0x80u | (cp & 0x3fu));
    length = 4;
  }
  return ono_v_str(bytes, length);
}

static size_t ono_utf8_decode_at(const unsigned char *bytes, size_t length,
                                 size_t offset, uint32_t *codepoint) {
  if (!bytes || offset >= length) {
    *codepoint = 0;
    return 0;
  }
  unsigned char lead = bytes[offset];
  size_t width = 1;
  uint32_t value = lead;
  uint32_t minimum = 0;
  if ((lead & 0xe0u) == 0xc0u) {
    width = 2;
    value = lead & 0x1fu;
    minimum = 0x80u;
  } else if ((lead & 0xf0u) == 0xe0u) {
    width = 3;
    value = lead & 0x0fu;
    minimum = 0x800u;
  } else if ((lead & 0xf8u) == 0xf0u) {
    width = 4;
    value = lead & 0x07u;
    minimum = 0x10000u;
  } else if (lead >= 0x80u) {
    *codepoint = 0xfffdu;
    return 1;
  }
  if (offset + width > length) {
    *codepoint = 0xfffdu;
    return 1;
  }
  for (size_t i = 1; i < width; i++) {
    unsigned char continuation = bytes[offset + i];
    if ((continuation & 0xc0u) != 0x80u) {
      *codepoint = 0xfffdu;
      return 1;
    }
    value = (value << 6) | (uint32_t)(continuation & 0x3fu);
  }
  if ((width > 1 && value < minimum) || value > 0x10ffffu
      || (value >= 0xd800u && value <= 0xdfffu)) {
    *codepoint = 0xfffdu;
    return 1;
  }
  *codepoint = value;
  return width;
}

OnoVal ono_string_utf16ColumnAtUtf8Offset(OnoVal text, OnoVal byte_offset) {
  const unsigned char *bytes = (const unsigned char *)ono_as_cstr(text);
  size_t length = (size_t)ono_string_len(text);
  int64_t requested = ono_as_int(byte_offset);
  size_t end = requested <= 0 ? 0 : (size_t)requested;
  if (end > length) end = length;
  while (end > 0 && end < length && (bytes[end] & 0xc0u) == 0x80u) end--;
  size_t line_start = end;
  while (line_start > 0 && bytes[line_start - 1] != '\n') line_start--;
  int64_t units = 0;
  for (size_t at = line_start; at < end;) {
    uint32_t codepoint = 0;
    size_t width = ono_utf8_decode_at(bytes, end, at, &codepoint);
    if (width == 0) break;
    if (units > INT64_MAX - (codepoint > 0xffffu ? 2 : 1)) {
      ono_panic("LSP UTF-16 column overflow");
    }
    units += codepoint > 0xffffu ? 2 : 1;
    at += width;
  }
  return ono_v_int(units);
}

OnoVal ono_string_utf8OffsetAtUtf16Position(OnoVal text, OnoVal line_value,
                                             OnoVal character_value) {
  const unsigned char *bytes = (const unsigned char *)ono_as_cstr(text);
  size_t length = (size_t)ono_string_len(text);
  int64_t wanted_line = ono_as_int(line_value);
  int64_t wanted_character = ono_as_int(character_value);
  if (wanted_line < 0) wanted_line = 0;
  if (wanted_character < 0) wanted_character = 0;
  size_t line_start = 0;
  int64_t line = 0;
  while (line < wanted_line && line_start < length) {
    const unsigned char *newline = memchr(bytes + line_start, '\n', length - line_start);
    if (!newline) return ono_v_int((int64_t)length);
    line_start = (size_t)(newline - bytes) + 1;
    line++;
  }
  if (line != wanted_line) return ono_v_int((int64_t)length);
  size_t line_end = line_start;
  while (line_end < length && bytes[line_end] != '\n') line_end++;
  int64_t units = 0;
  for (size_t at = line_start; at < line_end;) {
    if (units >= wanted_character) return ono_v_int((int64_t)at);
    uint32_t codepoint = 0;
    size_t width = ono_utf8_decode_at(bytes, line_end, at, &codepoint);
    if (width == 0) break;
    int64_t next_units = units + (codepoint > 0xffffu ? 2 : 1);
    if (next_units > wanted_character) return ono_v_int((int64_t)at);
    units = next_units;
    at += width;
  }
  return ono_v_int((int64_t)line_end);
}
OnoVal ono_string_slice(OnoVal s, OnoVal from, OnoVal to) {
  if (s.tag != ONO_TAG_STR) return ono_v_str("", 0);
  OnoStr *h = (OnoStr *)(uintptr_t)s.payload;
  if (!h) return ono_v_str("", 0);
  int64_t len = (int64_t)h->len;
  int64_t f = ono_as_int(from);
  int64_t t = ono_as_int(to);
  if (f < 0) f = 0;
  if (t < f) t = f;
  if (f > len) f = len;
  if (t > len) t = len;
  if (f == 0 && t == len) return s;
  if (f == t) return ono_string_value(&ono_empty_string);
  if (t - f == 1) {
    ono_char_strings_initialize();
    unsigned char byte = (unsigned char)ono_string_materialize(h)[f];
    return ono_string_value(&ono_char_strings[byte]);
  }
  OnoStr *slice = ono_string_new(ONO_STR_SLICE, (size_t)(t - f));
  if (h->kind == ONO_STR_SLICE && !h->flat) {
    slice->left = h->left;
    slice->offset = h->offset + (size_t)f;
  } else {
    slice->left = h;
    slice->offset = (size_t)f;
  }
  return ono_string_value(slice);
}
OnoVal ono_string_compare(OnoVal a, OnoVal b) {
  int c = strcmp(ono_as_cstr(a), ono_as_cstr(b));
  if (c < 0) return ono_v_adt0("Less");
  if (c > 0) return ono_v_adt0("Greater");
  return ono_v_adt0("Equal");
}
OnoVal ono_string_concat(OnoVal a, OnoVal b) {
  size_t na = (size_t)ono_string_len(a);
  size_t nb = (size_t)ono_string_len(b);
  if (na == 0) return b.tag == ONO_TAG_STR ? b : ono_v_str("", 0);
  if (nb == 0) return a.tag == ONO_TAG_STR ? a : ono_v_str("", 0);
  if (na > (size_t)INT64_MAX - nb) ono_panic("string length overflow");
  OnoStr *string = ono_string_new(ONO_STR_CONCAT, na + nb);
  string->left = (OnoStr *)(uintptr_t)a.payload;
  string->right = (OnoStr *)(uintptr_t)b.payload;
  return ono_string_value(string);
}
OnoVal ono_string_add(OnoVal a, OnoVal b) {
  return ono_string_concat(a, b);
}
OnoVal ono_int_toString(OnoVal n) {
  char buf[32];
  int m = snprintf(buf, sizeof buf, "%lld", (long long)ono_as_int(n));
  if (m < 0) m = 0;
  return ono_v_str(buf, m);
}
OnoVal ono_int_fromString(OnoVal s) {
  const char *p = ono_as_cstr(s);
  char *end = NULL;
  long long v = strtoll(p, &end, 10);
  if (end == p) return ono_v_err(ono_v_str("parse", 5));
  return ono_v_ok(ono_v_int((int64_t)v));
}

OnoVal ono_float_literalIsFinite(OnoVal text) {
  const char *source = ono_as_cstr(text);
  char *end = NULL;
  double value = strtod(source, &end);
  return ono_v_bool(end != source && *end == '\0' && isfinite(value));
}

void ono_panic(const char *msg) {
  fprintf(stderr, "ono panic: %s\n", msg ? msg : "(null)");
  abort();
}

void ono_panic_match(OnoVal value) {
  fprintf(stderr, "ono panic: non-exhaustive match (tag=%lld",
          (long long)value.tag);
  if (value.tag == ONO_TAG_ADT || value.tag == ONO_TAG_REC) {
    OnoRec *record = (OnoRec *)(uintptr_t)value.payload;
    if (record && record->schema->name) {
      fprintf(stderr, ", constructor=%s", record->schema->name);
    }
  }
  fprintf(stderr, ")\n");
  abort();
}

void ono_panic_val(OnoVal value) {
  OnoVal message = ono_inspect(value);
  fprintf(stderr, "ono panic: %s\n", ono_as_cstr(message));
  abort();
}

OnoVal ono_field(OnoVal base, const char *name) {
  if (base.tag == ONO_TAG_SOME || base.tag == ONO_TAG_OK || base.tag == ONO_TAG_ERR) {
    if (name && strcmp(name, "value") == 0) {
      OnoBox *b = (OnoBox *)(uintptr_t)base.payload;
      return b ? b->inner : ono_v_none();
    }
  }
  if (base.tag == ONO_TAG_ADT || base.tag == ONO_TAG_REC) {
    OnoRec *r = (OnoRec *)(uintptr_t)base.payload;
    if (!r) return ono_v_none();
    for (int64_t i = 0; i < r->schema->n; i++) {
      if (r->schema->keys[i] && name &&
          strcmp(r->schema->keys[i], name) == 0) return r->vals[i];
    }
    return ono_v_none();
  }
  return ono_v_none();
}

OnoVal ono_optional_field(OnoVal option, const char *name) {
  if (option.tag == ONO_TAG_NONE) return ono_v_none();
  if (option.tag != ONO_TAG_SOME) ono_panic("?. requires an Option value");
  OnoVal payload = ono_option_unwrap(option);
  return ono_option_flatten(ono_field(payload, name));
}

OnoVal ono_index_get(OnoVal base, OnoVal key) {
  if (ono_val_is_list(base)) {
    if (key.tag != ONO_TAG_INT) ono_panic("list index must be an Int");
    int64_t index = ono_as_int(key);
    int64_t length = ono_list_len(base);
    if (index < 0 || index >= length) return ono_v_none();
    return ono_v_some(ono_list_get(base, index));
  }
  if (base.tag == ONO_TAG_STR) {
    if (key.tag != ONO_TAG_INT) ono_panic("string index must be an Int");
    int64_t index = ono_as_int(key);
    int64_t length = ono_string_len(base);
    if (index < 0 || index >= length) return ono_v_none();
    return ono_v_some(ono_v_str(ono_as_cstr(base) + index, 1));
  }
  if (base.tag == ONO_TAG_REC || base.tag == ONO_TAG_ADT) {
    OnoRec *record = (OnoRec *)(uintptr_t)base.payload;
    if (record && record->schema->name &&
        strcmp(record->schema->name, "Dict") == 0) {
      return ono_dict_get(base, key);
    }
    if (key.tag != ONO_TAG_STR) ono_panic("record index must be a String");
    const char *wanted = ono_as_cstr(key);
    if (!record) return ono_v_none();
    for (int64_t i = 0; i < record->schema->n; i++) {
      if (record->schema->keys[i] &&
          strcmp(record->schema->keys[i], wanted) == 0) {
        return ono_v_some(record->vals[i]);
      }
    }
    return ono_v_none();
  }
  ono_panic("indexing requires a list, string, or record");
}

OnoVal ono_list_get(OnoVal list, int64_t i) {
  if (!ono_val_is_list(list)) return ono_v_none();
  OnoList *L = (OnoList *)(uintptr_t)list.payload;
  int64_t offset = ono_list_value_offset(list);
  if (!L || i < 0 || offset > L->len || i >= L->len - offset) return ono_v_none();
#if !ONO_OFFSET_LIST_VIEWS
  if (L->kind == ONO_LIST_SLICE) {
    return ono_list_get(ono_list_value(L->base), L->offset + i);
  }
#endif
  return ono_list_materialize(L)[offset + i];
}
int64_t ono_list_len(OnoVal list) {
  if (!ono_val_is_list(list)) return 0;
  OnoList *L = (OnoList *)(uintptr_t)list.payload;
  int64_t offset = ono_list_value_offset(list);
  return L && offset <= L->len ? L->len - offset : 0;
}

/* Persistent nodes store a node pointer rather than an OnoVal. Materialize a
 * rare offset view before using it as such a base; the dominant parser path
 * only traverses views and never pays this copy. */
static OnoList *ono_list_node_for_base(OnoVal list) {
  if (!ono_val_is_list(list)) return &ono_empty_list;
  OnoList *source = (OnoList *)(uintptr_t)list.payload;
  int64_t offset = ono_list_value_offset(list);
  if (!source || source->len == 0) return &ono_empty_list;
  if (offset == 0) return source;
  int64_t n = ono_list_len(list);
  OnoList *copy = ono_list_new_array(n);
  for (int64_t i = 0; i < n; i++) copy->items[i] = ono_list_get(list, i);
  return copy;
}
OnoVal ono_list_prepend(OnoVal item, OnoVal onto) {
  int64_t n = ono_list_len(onto);
  if (n == INT64_MAX) ono_panic("list length overflow");
  OnoList *L = ono_list_new(ONO_LIST_PREPEND, n + 1);
  L->base = ono_list_node_for_base(onto);
  L->item = item;
  return ono_list_value(L);
}
OnoVal ono_list_append(OnoVal item, OnoVal onto) {
  int64_t n = ono_list_len(onto);
  if (n == INT64_MAX) ono_panic("list length overflow");
  OnoList *L = ono_list_new(ONO_LIST_APPEND, n + 1);
  L->base = ono_list_node_for_base(onto);
  L->item = item;
  return ono_list_value(L);
}
OnoVal ono_list_drop(OnoVal list, int64_t n) {
  if (!ono_val_is_list(list)) return ono_v_list(NULL, 0);
  OnoList *O = (OnoList *)(uintptr_t)list.payload;
  int64_t length = ono_list_len(list);
  if (!O || n >= length) return ono_v_list(NULL, 0);
  if (n <= 0) return list;
#if ONO_OFFSET_LIST_VIEWS
  int64_t offset = ono_list_value_offset(list);
  /* A cons-list tail is already stored explicitly. Walk those links so the
   * parser keeps O(1) head/tail traversal; reserve tagged offsets for arrays
   * and append/slice nodes where they avoid allocating suffix objects. */
  while (n > 0 && offset == 0 && O->kind == ONO_LIST_PREPEND) {
    O = O->base ? O->base : &ono_empty_list;
    n--;
  }
  return ono_list_value_at(O, offset + n);
#else
  OnoList *current = O;
  for (int64_t i = 0; i < n; i++) {
    if (!current->tail) {
      if (current->len == 1) {
        current->tail = &ono_empty_list;
      } else if (current->kind == ONO_LIST_PREPEND) {
        current->tail = current->base ? current->base : &ono_empty_list;
      } else {
        OnoList *tail = ono_list_new(ONO_LIST_SLICE, current->len - 1);
        if (current->kind == ONO_LIST_SLICE) {
          tail->base = current->base;
          tail->offset = current->offset + 1;
        } else {
          tail->base = current;
          tail->offset = 1;
        }
        current->tail = tail;
      }
    }
    current = current->tail;
  }
  return ono_list_value(current);
#endif
}
OnoVal ono_debug_list(OnoVal list) {
  fprintf(stderr, "ono_debug_list tag=%lld len=%lld payload=%llx\n",
          (long long)list.tag, (long long)ono_list_len(list),
          (unsigned long long)list.payload);
  if (ono_val_is_list(list)) {
    OnoList *O = (OnoList *)(uintptr_t)list.payload;
    if (O) {
      fprintf(stderr, "  O->len=%lld\n", (long long)O->len);
    }
  }
  return list;
}
OnoVal ono_list_head(OnoVal list) {
  if (!ono_val_is_list(list) || ono_list_len(list) == 0) return ono_v_none();
  return ono_v_some(ono_list_get(list, 0));
}
OnoVal ono_list_tail(OnoVal list) {
  if (!ono_val_is_list(list) || ono_list_len(list) == 0) return ono_v_none();
  return ono_v_some(ono_list_drop(list, 1));
}
OnoVal ono_list_reverse(OnoVal list) {
  if (!ono_val_is_list(list)) return ono_v_list(NULL, 0);
  int64_t n = ono_list_len(list);
  if (n == 0) return ono_v_list(NULL, 0);
  OnoList *L = ono_list_new_array(n);
  for (int64_t i = 0; i < n; i++) L->items[i] = ono_list_get(list, n - 1 - i);
  return ono_list_value(L);
}
OnoVal ono_list_last(OnoVal list) {
  if (!ono_val_is_list(list)) return ono_v_none();
  int64_t n = ono_list_len(list);
  if (n == 0) return ono_v_none();
  return ono_v_some(ono_list_get(list, n - 1));
}
OnoVal ono_list_dropLast(OnoVal list) {
  if (!ono_val_is_list(list)) return ono_v_list(NULL, 0);
  OnoList *O = (OnoList *)(uintptr_t)list.payload;
  int64_t n = ono_list_len(list);
  if (!O || n <= 1) return ono_v_list(NULL, 0);
  if (ono_list_value_offset(list) == 0 && O->kind == ONO_LIST_APPEND && O->base) {
    return ono_list_value(O->base);
  }
  OnoList *prefix = ono_list_new_array(n - 1);
  for (int64_t i = 0; i < n - 1; i++) prefix->items[i] = ono_list_get(list, i);
  return ono_list_value(prefix);
}
static int ono_vals_eq(OnoVal a, OnoVal b) {
  return ono_as_bool(ono_rt_eq(a, b));
}
OnoVal ono_list_find(OnoVal list, OnoVal item) {
  if (!ono_val_is_list(list)) return ono_v_none();
  int64_t n = ono_list_len(list);
  for (int64_t i = 0; i < n; i++) {
    OnoVal value = ono_list_get(list, i);
    if (ono_vals_eq(value, item)) return ono_v_some(value);
  }
  return ono_v_none();
}

OnoVal ono_list_map(OnoVal list, OnoVal transform) {
  if (!ono_val_is_list(list)) ono_panic("list.map: expected list");
  int64_t n = ono_list_len(list);
  OnoList *mapped = ono_list_new_array(n);
  for (int64_t i = 0; i < n; i++) {
    mapped->items[i] = ono_apply1(transform, ono_list_get(list, i));
  }
  return ono_list_value(mapped);
}

OnoVal ono_list_filter(OnoVal list, OnoVal predicate) {
  if (!ono_val_is_list(list)) ono_panic("list.filter: expected list");
  int64_t n = ono_list_len(list);
  /* Allocate once at the maximum possible result size, then expose only the
   * initialized prefix. This keeps filtering linear and inside the bounded
   * Ono arena rather than growing an untracked C buffer. */
  OnoList *filtered = ono_list_new_array(n);
  int64_t kept = 0;
  for (int64_t i = 0; i < n; i++) {
    OnoVal item = ono_list_get(list, i);
    OnoVal decision = ono_apply1(predicate, item);
    if (ono_is_tag(decision, "Keep")) filtered->items[kept++] = item;
    else if (!ono_is_tag(decision, "Drop")) {
      ono_panic("list.filter: predicate must return Keep or Drop");
    }
  }
  filtered->len = kept;
  return ono_list_value(filtered);
}

OnoVal ono_list_fold(OnoVal list, OnoVal from, OnoVal folder) {
  if (!ono_val_is_list(list)) ono_panic("list.fold: expected list");
  int64_t n = ono_list_len(list);
  OnoVal acc = from;
  for (int64_t i = 0; i < n; i++) {
    acc = ono_apply2(folder, acc, ono_list_get(list, i));
  }
  return acc;
}

OnoVal ono_list_sort(OnoVal list, OnoVal compare) {
  if (!ono_val_is_list(list)) ono_panic("list.sort: expected list");
  int64_t n = ono_list_len(list);
  OnoList *sorted = ono_list_new_array(n);
  for (int64_t i = 0; i < n; i++) sorted->items[i] = ono_list_get(list, i);
  /* Stable insertion sort uses no unbounded workspace. It is deliberately
   * simple; callers needing large sorts will eventually want a GC-backed
   * scratch arena, while this implementation cannot trigger swap pressure. */
  for (int64_t i = 1; i < n; i++) {
    OnoVal item = sorted->items[i];
    int64_t j = i;
    while (j > 0) {
      OnoVal order = ono_apply2(compare, sorted->items[j - 1], item);
      if (!ono_is_tag(order, "Greater")) break;
      sorted->items[j] = sorted->items[j - 1];
      j--;
    }
    sorted->items[j] = item;
  }
  return ono_list_value(sorted);
}

OnoVal ono_result_map(OnoVal result, OnoVal transform) {
  if (ono_is_tag(result, "Err")) return result;
  if (!ono_is_tag(result, "Ok")) ono_panic("result.map: expected Result");
  return ono_v_ok(ono_apply1(transform, ono_tag_arg(result, 0)));
}

OnoVal ono_result_mapErr(OnoVal result, OnoVal transform) {
  if (ono_is_tag(result, "Ok")) return result;
  if (!ono_is_tag(result, "Err")) ono_panic("result.mapErr: expected Result");
  return ono_v_err(ono_apply1(transform, ono_tag_arg(result, 0)));
}

#define ONO_INSPECT_CAP 65536u
typedef struct {
  char bytes[ONO_INSPECT_CAP];
  size_t len;
} OnoInspectBuf;

static void ono_inspect_append(OnoInspectBuf *out, const char *text) {
  if (!text || out->len >= ONO_INSPECT_CAP - 1) return;
  size_t available = ONO_INSPECT_CAP - 1 - out->len;
  size_t n = strlen(text);
  if (n > available) n = available;
  memcpy(out->bytes + out->len, text, n);
  out->len += n;
  out->bytes[out->len] = '\0';
}

static void ono_inspect_value(OnoInspectBuf *out, OnoVal value, unsigned depth) {
  if (depth >= 64) {
    ono_inspect_append(out, "<depth-limit>");
    return;
  }
  if (ono_val_is_list(value)) {
    int64_t n = ono_list_len(value);
    ono_inspect_append(out, "[");
    int64_t shown = n > 256 ? 256 : n;
    for (int64_t i = 0; i < shown; i++) {
      if (i != 0) ono_inspect_append(out, ", ");
      ono_inspect_value(out, ono_list_get(value, i), depth + 1);
    }
    if (shown < n) ono_inspect_append(out, ", …");
    ono_inspect_append(out, "]");
    return;
  }
  char number[64];
  switch (value.tag) {
    case ONO_TAG_UNIT: ono_inspect_append(out, "void"); return;
    case ONO_TAG_INT:
      snprintf(number, sizeof number, "%lld", (long long)value.payload);
      ono_inspect_append(out, number); return;
    case ONO_TAG_BOOL: ono_inspect_append(out, value.payload ? "true" : "false"); return;
    case ONO_TAG_FLOAT:
      snprintf(number, sizeof number, "%g", ono_as_float(value));
      ono_inspect_append(out, number); return;
    case ONO_TAG_STR:
      ono_inspect_append(out, "\"");
      ono_inspect_append(out, ono_as_cstr(value));
      ono_inspect_append(out, "\""); return;
    case ONO_TAG_NONE: ono_inspect_append(out, "None"); return;
    case ONO_TAG_FN: ono_inspect_append(out, "<function>"); return;
    case ONO_TAG_SOME:
    case ONO_TAG_OK:
    case ONO_TAG_ERR: {
      const char *name = value.tag == ONO_TAG_SOME ? "Some" :
                         value.tag == ONO_TAG_OK ? "Ok" : "Err";
      OnoBox *box = (OnoBox *)(uintptr_t)value.payload;
      ono_inspect_append(out, name);
      ono_inspect_append(out, "(");
      ono_inspect_value(out, box ? box->inner : ono_v_none(), depth + 1);
      ono_inspect_append(out, ")");
      return;
    }
    case ONO_TAG_ADT:
    case ONO_TAG_REC: {
      OnoRec *record = (OnoRec *)(uintptr_t)value.payload;
      const char *name = record && record->schema->name
          ? record->schema->name : "Record";
      ono_inspect_append(out, value.tag == ONO_TAG_ADT ? name : "{ ");
      if (!record || record->schema->n == 0) {
        if (value.tag == ONO_TAG_REC) ono_inspect_append(out, "}");
        return;
      }
      if (value.tag == ONO_TAG_ADT) ono_inspect_append(out, "(");
      int64_t shown = record->schema->n > 256 ? 256 : record->schema->n;
      for (int64_t i = 0; i < shown; i++) {
        if (i != 0) ono_inspect_append(out, ", ");
        if (record->schema->keys && record->schema->keys[i]) {
          ono_inspect_append(out, record->schema->keys[i]);
          ono_inspect_append(out, ": ");
        }
        ono_inspect_value(out, record->vals[i], depth + 1);
      }
      if (shown < record->schema->n) ono_inspect_append(out, ", …");
      ono_inspect_append(out, value.tag == ONO_TAG_ADT ? ")" : " }");
      return;
    }
    default: ono_inspect_append(out, "<invalid-value>"); return;
  }
}

OnoVal ono_inspect(OnoVal value) {
  OnoInspectBuf out = {{0}, 0};
  ono_inspect_value(&out, value, 0);
  return ono_v_str(out.bytes, (int64_t)out.len);
}
bool ono_is_tag(OnoVal v, const char *name) {
  if (!name) return false;
  if (strcmp(name, "None") == 0) return v.tag == ONO_TAG_NONE;
  if (strcmp(name, "Some") == 0) return v.tag == ONO_TAG_SOME;
  if (strcmp(name, "Ok") == 0) return v.tag == ONO_TAG_OK;
  if (strcmp(name, "Err") == 0) return v.tag == ONO_TAG_ERR;
  if (v.tag == ONO_TAG_ADT || v.tag == ONO_TAG_REC) {
    OnoRec *r = (OnoRec *)(uintptr_t)v.payload;
    return r && r->schema->name && strcmp(r->schema->name, name) == 0;
  }
  return false;
}
OnoVal ono_tag_arg(OnoVal v, int64_t i) {
  if (v.tag == ONO_TAG_SOME || v.tag == ONO_TAG_OK || v.tag == ONO_TAG_ERR) {
    if (i == 0) {
      OnoBox *b = (OnoBox *)(uintptr_t)v.payload;
      return b ? b->inner : ono_v_none();
    }
    return ono_v_none();
  }
  if (v.tag == ONO_TAG_ADT || v.tag == ONO_TAG_REC) {
    OnoRec *r = (OnoRec *)(uintptr_t)v.payload;
    if (!r || i < 0 || i >= r->schema->n) return ono_v_none();
    return r->vals[i];
  }
  if (ono_val_is_list(v)) return ono_list_get(v, i);
  return ono_v_none();
}

static OnoVal ok_int(int64_t n) { return ono_v_ok(ono_v_int(n)); }
static OnoVal ok_float(double d) { return ono_v_ok(ono_v_float(d)); }
static int is_num(OnoVal v) {
  return v.tag == ONO_TAG_INT || v.tag == ONO_TAG_FLOAT;
}
OnoVal ono_rt_add(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_STR || b.tag == ONO_TAG_STR) {
    char ba[32], bb[32];
    if (a.tag != ONO_TAG_STR) {
      if (a.tag == ONO_TAG_FLOAT) snprintf(ba, sizeof ba, "%g", ono_as_float(a));
      else snprintf(ba, sizeof ba, "%lld", (long long)ono_as_int(a));
      a = ono_v_str(ba, (int64_t)strlen(ba));
    }
    if (b.tag != ONO_TAG_STR) {
      if (b.tag == ONO_TAG_FLOAT) snprintf(bb, sizeof bb, "%g", ono_as_float(b));
      else snprintf(bb, sizeof bb, "%lld", (long long)ono_as_int(b));
      b = ono_v_str(bb, (int64_t)strlen(bb));
    }
    return ono_string_concat(a, b);
  }
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT) {
    if (!is_num(a) || !is_num(b)) return ono_v_err(ono_v_str("add", 3));
    return ok_float(ono_as_float(a) + ono_as_float(b));
  }
  if (a.tag == ONO_TAG_INT && b.tag == ONO_TAG_INT) return ok_int(a.payload + b.payload);
  return ono_v_err(ono_v_str("add", 3));
}
OnoVal ono_rt_sub(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT) {
    if (!is_num(a) || !is_num(b)) return ono_v_err(ono_v_str("sub", 3));
    return ok_float(ono_as_float(a) - ono_as_float(b));
  }
  return ok_int(ono_as_int(a) - ono_as_int(b));
}
OnoVal ono_rt_mul(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT) {
    if (!is_num(a) || !is_num(b)) return ono_v_err(ono_v_str("mul", 3));
    return ok_float(ono_as_float(a) * ono_as_float(b));
  }
  return ok_int(ono_as_int(a) * ono_as_int(b));
}
OnoVal ono_rt_div(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT) {
    if (!is_num(a) || !is_num(b)) return ono_v_err(ono_v_str("div", 3));
    double d = ono_as_float(b);
    if (d == 0.0) return ono_v_err(ono_v_str("div0", 4));
    return ok_float(ono_as_float(a) / d);
  }
  int64_t d = ono_as_int(b);
  if (d == 0) return ono_v_err(ono_v_str("div0", 4));
  return ok_int(ono_as_int(a) / d);
}
OnoVal ono_rt_rem(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT) {
    if (!is_num(a) || !is_num(b)) return ono_v_err(ono_v_str("rem", 3));
    double d = ono_as_float(b);
    if (d == 0.0) return ono_v_err(ono_v_str("rem0", 4));
    return ok_float(fmod(ono_as_float(a), d));
  }
  int64_t d = ono_as_int(b);
  if (d == 0) return ono_v_err(ono_v_str("rem0", 4));
  return ok_int(ono_as_int(a) % d);
}
OnoVal ono_rt_eq(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT) {
    if (!is_num(a) || !is_num(b)) return ono_v_bool(false);
    return ono_v_bool(ono_as_float(a) == ono_as_float(b));
  }
  if (ono_val_is_list(a) || ono_val_is_list(b)) {
    if (!ono_val_is_list(a) || !ono_val_is_list(b)) return ono_v_bool(false);
    int64_t na = ono_list_len(a), nb = ono_list_len(b);
    if (na != nb) return ono_v_bool(false);
    for (int64_t i = 0; i < na; i++) {
      if (!ono_as_bool(ono_rt_eq(ono_list_get(a, i), ono_list_get(b, i)))) {
        return ono_v_bool(false);
      }
    }
    return ono_v_bool(true);
  }
  if (a.tag != b.tag) return ono_v_bool(false);
  if (a.tag == ONO_TAG_INT || a.tag == ONO_TAG_BOOL) {
    return ono_v_bool(a.payload == b.payload);
  }
  if (a.tag == ONO_TAG_STR) {
    return ono_v_bool(strcmp(ono_as_cstr(a), ono_as_cstr(b)) == 0);
  }
  if (a.tag == ONO_TAG_NONE || a.tag == ONO_TAG_UNIT) {
    return ono_v_bool(true);
  }
  if (a.tag == ONO_TAG_SOME || a.tag == ONO_TAG_OK || a.tag == ONO_TAG_ERR) {
    return ono_rt_eq(ono_tag_arg(a, 0), ono_tag_arg(b, 0));
  }
  if (a.tag == ONO_TAG_ADT || a.tag == ONO_TAG_REC) {
    /* Nullary/same-name tags must compare by name, not allocation identity
       (each Yes_get() allocates a fresh ADT). */
    OnoRec *ra = (OnoRec *)(uintptr_t)a.payload;
    OnoRec *rb = (OnoRec *)(uintptr_t)b.payload;
    if (!ra || !rb) return ono_v_bool(ra == rb);
    const char *na = ra->schema->name ? ra->schema->name : "";
    const char *nb = rb->schema->name ? rb->schema->name : "";
    if (strcmp(na, nb) != 0) return ono_v_bool(false);
    if (ra->schema->n != rb->schema->n) return ono_v_bool(false);
    for (int64_t i = 0; i < ra->schema->n; i++) {
      const char *ka = ra->schema->keys && ra->schema->keys[i]
          ? ra->schema->keys[i] : "";
      const char *kb = rb->schema->keys && rb->schema->keys[i]
          ? rb->schema->keys[i] : "";
      if (strcmp(ka, kb) != 0) return ono_v_bool(false);
      if (!ono_as_bool(ono_rt_eq(ra->vals[i], rb->vals[i]))) return ono_v_bool(false);
    }
    return ono_v_bool(true);
  }
  return ono_v_bool(a.payload == b.payload);
}
OnoVal ono_rt_ne(OnoVal a, OnoVal b) { return ono_v_bool(!ono_as_bool(ono_rt_eq(a, b))); }
OnoVal ono_rt_lt(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT)
    return ono_v_bool(ono_as_float(a) < ono_as_float(b));
  return ono_v_bool(ono_as_int(a) < ono_as_int(b));
}
OnoVal ono_rt_le(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT)
    return ono_v_bool(ono_as_float(a) <= ono_as_float(b));
  return ono_v_bool(ono_as_int(a) <= ono_as_int(b));
}
OnoVal ono_rt_gt(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT)
    return ono_v_bool(ono_as_float(a) > ono_as_float(b));
  return ono_v_bool(ono_as_int(a) > ono_as_int(b));
}
OnoVal ono_rt_ge(OnoVal a, OnoVal b) {
  if (a.tag == ONO_TAG_FLOAT || b.tag == ONO_TAG_FLOAT)
    return ono_v_bool(ono_as_float(a) >= ono_as_float(b));
  return ono_v_bool(ono_as_int(a) >= ono_as_int(b));
}
OnoVal ono_rt_and(OnoVal a, OnoVal b) { return ono_v_bool(ono_as_bool(a) && ono_as_bool(b)); }
OnoVal ono_rt_or(OnoVal a, OnoVal b) { return ono_v_bool(ono_as_bool(a) || ono_as_bool(b)); }
OnoVal ono_rt_not(OnoVal a) { return ono_v_bool(!ono_as_bool(a)); }
OnoVal ono_rt_neg(OnoVal a) {
  if (a.tag == ONO_TAG_FLOAT) return ono_v_float(-ono_as_float(a));
  return ono_v_int(-ono_as_int(a));
}

void ono_print(OnoVal v) {
  if (v.tag == ONO_TAG_FLOAT) printf("%g\n", ono_as_float(v));
  else if (v.tag == ONO_TAG_INT) printf("%lld\n", (long long)v.payload);
  else if (v.tag == ONO_TAG_BOOL) printf("%s\n", v.payload ? "true" : "false");
  else if (v.tag == ONO_TAG_STR) printf("%s\n", ono_as_cstr(v));
  else printf("(val tag=%lld)\n", (long long)v.tag);
}
void ono_eprint(OnoVal v) {
  if (v.tag == ONO_TAG_INT) fprintf(stderr, "%lld\n", (long long)v.payload);
  else if (v.tag == ONO_TAG_BOOL) fprintf(stderr, "%s\n", v.payload ? "true" : "false");
  else if (v.tag == ONO_TAG_STR) fprintf(stderr, "%s\n", ono_as_cstr(v));
  else fprintf(stderr, "(val tag=%lld)\n", (long long)v.tag);
}
int ono_main_exit_code(OnoVal v) {
  if (v.tag == ONO_TAG_INT) return (int)v.payload;
  if (v.tag == ONO_TAG_OK) {
    OnoBox *b = (OnoBox *)(uintptr_t)v.payload;
    if (b && b->inner.tag == ONO_TAG_INT) return (int)b->inner.payload;
    return 0;
  }
  if (v.tag == ONO_TAG_ERR) return 1;
  return 0;
}


static OnoVal ono_io_err(const char *msg) {
  const char *keys[1] = {"message"};
  OnoVal vals[1];
  vals[0] = ono_v_str(msg ? msg : "io", (int64_t)strlen(msg ? msg : "io"));
  return ono_v_err(ono_v_rec("IoError", keys, vals, 1));
}

static const char *ono_error_kind_for_errno(int error_code) {
  switch (error_code) {
    case ENOENT:
    case ENOTDIR: return "NotFound";
    case EACCES:
    case EPERM: return "PermissionDenied";
    case EEXIST: return "AlreadyExists";
    case EINVAL:
    case ENAMETOOLONG: return "InvalidInput";
    case EILSEQ: return "InvalidData";
    case ETIMEDOUT: return "TimedOut";
    case EPIPE: return "BrokenPipe";
    case EMFILE:
    case ENFILE:
    case ENOMEM:
    case ENOSPC:
    case EFBIG: return "ResourceLimit";
#ifdef ENOTSUP
    case ENOTSUP: return "Unsupported";
#endif
    case EINTR: return "Interrupted";
    default: return "Other";
  }
}

static OnoVal ono_system_error_value(const char *kind, const char *operation,
                                     OnoVal subject, int error_code,
                                     const char *message) {
  const char *keys[5] = {"kind", "operation", "subject", "code", "message"};
  OnoVal vals[5];
  vals[0] = ono_v_adt0(kind ? kind : "Other");
  vals[1] = ono_v_str(operation ? operation : "posix", (int64_t)strlen(operation ? operation : "posix"));
  vals[2] = subject.tag == ONO_TAG_STR ? ono_v_some(subject) : ono_v_none();
  vals[3] = error_code == 0 ? ono_v_none() : ono_v_some(ono_v_int(error_code));
  vals[4] = ono_v_str(message ? message : "POSIX operation failed",
                      (int64_t)strlen(message ? message : "POSIX operation failed"));
  return ono_v_rec("SystemError", keys, vals, 5);
}

static OnoVal ono_system_errno_value(const char *operation, OnoVal subject,
                                     int error_code) {
  return ono_system_error_value(ono_error_kind_for_errno(error_code), operation,
                                subject, error_code, strerror(error_code));
}

static OnoVal ono_system_errno_result(const char *operation, OnoVal subject,
                                      int error_code) {
  return ono_v_err(ono_system_errno_value(operation, subject, error_code));
}

static OnoVal ono_system_limit_result(const char *operation, OnoVal subject,
                                      const char *message) {
  return ono_v_err(ono_system_error_value("ResourceLimit", operation, subject,
                                         0, message));
}

OnoVal ono_posix_print(OnoVal msg) { ono_print(msg); return ono_v_adt0("Printed"); }
OnoVal ono_posix_eprint(OnoVal msg) { ono_eprint(msg); return ono_v_adt0("Printed"); }
OnoVal ono_posix_write(OnoVal msg) {
  fputs(ono_as_cstr(msg), stdout);
  fflush(stdout);
  return ono_v_adt0("Written");
}
OnoVal ono_posix_ewrite(OnoVal msg) {
  fputs(ono_as_cstr(msg), stderr);
  fflush(stderr);
  return ono_v_adt0("Written");
}

static int g_argc = 0;
static char **g_argv = NULL;
/* Forward: framed reader used by `ono lsp` and readLspMessage. */
OnoVal ono_posix_read_lsp_message(OnoVal unused);

/* When argv is `ono lsp`, read_stdin returns one LSP frame at a time so the
 * selfhost server can loop without a dedicated emit mapping for a new POSIX
 * (seed bootstrap). Explicit `readLspMessage` uses the same frame reader. */
static int ono_argv_is_lsp(void) {
  return g_argc >= 2 && g_argv && g_argv[1] && strcmp(g_argv[1], "lsp") == 0;
}

OnoVal ono_posix_read_stdin(OnoVal unused) {
  (void)unused;
  if (ono_argv_is_lsp()) {
    return ono_posix_read_lsp_message(unused);
  }
  size_t cap = 4096, len = 0;
  char *buf = malloc(cap);
  if (!buf) abort();
  for (;;) {
    if (len + 1024 > cap) {
      cap *= 2;
      buf = realloc(buf, cap);
      if (!buf) abort();
    }
    size_t n = fread(buf + len, 1, 1024, stdin);
    len += n;
    if (n < 1024) break;
  }
  OnoVal out = ono_v_str(buf, (int64_t)len);
  free(buf);
  return ono_v_ok(out);
}

/* Read one LSP message: headers ending in blank line, then Content-Length body. */
OnoVal ono_posix_read_lsp_message(OnoVal unused) {
  (void)unused;
  size_t hcap = 256, hlen = 0;
  char *hdr = malloc(hcap);
  if (!hdr) abort();
  int content_length = -1;
  for (;;) {
    int c = fgetc(stdin);
    if (c == EOF) {
      free(hdr);
      return ono_io_err("EOF");
    }
    if (hlen + 2 > hcap) {
      hcap *= 2;
      hdr = realloc(hdr, hcap);
      if (!hdr) abort();
    }
    hdr[hlen++] = (char)c;
    /* Detect end of headers: \r\n\r\n or \n\n */
    if (hlen >= 4 && hdr[hlen - 4] == '\r' && hdr[hlen - 3] == '\n'
        && hdr[hlen - 2] == '\r' && hdr[hlen - 1] == '\n') {
      break;
    }
    if (hlen >= 2 && hdr[hlen - 2] == '\n' && hdr[hlen - 1] == '\n') {
      break;
    }
    /* Safety: headers should be small */
    if (hlen > 65536) {
      free(hdr);
      return ono_io_err("LSP headers too large");
    }
  }
  hdr[hlen] = 0;
  /* Parse Content-Length (case-insensitive key) */
  {
    const char *p = hdr;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n') p++;
      size_t linelen = (size_t)(p - line);
      if (p > line && *(p - 1) == '\r') linelen--;
      if (linelen >= 15) {
        /* "Content-Length:" */
        int match = 1;
        const char *key = "content-length:";
        for (int i = 0; key[i]; i++) {
          char ch = line[i];
          if (ch >= 'A' && ch <= 'Z') ch = (char)(ch - 'A' + 'a');
          if (ch != key[i]) { match = 0; break; }
        }
        if (match) {
          const char *num = line + 15;
          while (*num == ' ' || *num == '\t') num++;
          content_length = 0;
          while (*num >= '0' && *num <= '9') {
            content_length = content_length * 10 + (*num - '0');
            num++;
          }
        }
      }
      if (*p == '\n') p++;
    }
  }
  free(hdr);
  if (content_length < 0) {
    return ono_io_err("missing Content-Length");
  }
  if (content_length > 64 * 1024 * 1024) {
    return ono_io_err("LSP body too large");
  }
  char *body = malloc((size_t)content_length + 1);
  if (!body) abort();
  size_t got = 0;
  while (got < (size_t)content_length) {
    size_t n = fread(body + got, 1, (size_t)content_length - got, stdin);
    if (n == 0) {
      free(body);
      return ono_io_err("EOF mid-body");
    }
    got += n;
  }
  body[content_length] = 0;
  OnoVal out = ono_v_str(body, (int64_t)content_length);
  free(body);
  return ono_v_ok(out);
}

OnoVal ono_posix_read_text(OnoVal path) {
  const char *pp = ono_as_cstr(path);
  FILE *f = fopen(pp, "rb");
  if (!f) return ono_io_err("No such file or directory");
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (n < 0) { fclose(f); return ono_io_err("ftell failed"); }
  char *buf = malloc((size_t)n + 1);
  if (!buf) { fclose(f); abort(); }
  size_t rd = fread(buf, 1, (size_t)n, f);
  fclose(f);
  buf[rd] = 0;
  OnoVal s = ono_v_str(buf, (int64_t)rd);
  free(buf);
  return ono_v_ok(s);
}
OnoVal ono_posix_write_text(OnoVal path, OnoVal contents) {
  FILE *f = fopen(ono_as_cstr(path), "wb");
  if (!f) return ono_io_err("cannot write");
  const char *s = ono_as_cstr(contents);
  size_t len = (size_t)ono_string_len(contents);
  size_t written = fwrite(s, 1, len, f);
  if (written != len || fclose(f) != 0) return ono_io_err("cannot write complete file");
  return ono_v_ok(ono_v_adt0("Written"));
}

OnoVal ono_posix_read_bytes(OnoVal path) {
  const char *pp = ono_as_cstr(path);
  FILE *f = fopen(pp, "rb");
  if (!f) return ono_io_err(strerror(errno));
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return ono_io_err("cannot seek file");
  }
  long end = ftell(f);
  if (end < 0 || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return ono_io_err("cannot determine file size");
  }
  size_t len = (size_t)end;
  char *buf = malloc(len == 0 ? 1 : len);
  if (!buf) {
    fclose(f);
    return ono_io_err("out of memory reading file");
  }
  size_t read = fread(buf, 1, len, f);
  if (read != len || ferror(f)) {
    free(buf);
    fclose(f);
    return ono_io_err("cannot read complete file");
  }
  fclose(f);
  OnoVal bytes = ono_v_str(buf, (int64_t)len);
  free(buf);
  return ono_v_ok(bytes);
}

OnoVal ono_posix_write_bytes(OnoVal path, OnoVal contents) {
  FILE *f = fopen(ono_as_cstr(path), "wb");
  if (!f) return ono_io_err(strerror(errno));
  const char *data = ono_as_cstr(contents);
  size_t len = (size_t)ono_string_len(contents);
  size_t written = fwrite(data, 1, len, f);
  if (written != len || fclose(f) != 0) return ono_io_err("cannot write complete file");
  return ono_v_ok(ono_v_adt0("Written"));
}

OnoVal ono_posix_exists(OnoVal path) {
  return access(ono_as_cstr(path), F_OK) == 0 ? ono_v_some(ono_v_adt0("Written")) : ono_v_none();
}

static OnoVal ono_path_record(OnoVal value) {
  const char *keys[1] = {"value"};
  OnoVal vals[1] = {value};
  return ono_v_rec("Path", keys, vals, 1);
}

static OnoVal ono_path_string(OnoVal path) {
  return ono_field(path, "value");
}

static bool ono_string_has_nul(OnoVal value) {
  const char *bytes = ono_as_cstr(value);
  int64_t length = ono_string_len(value);
  return length > 0 && memchr(bytes, 0, (size_t)length) != NULL;
}

OnoVal ono_posix_path_from_string(OnoVal value) {
  if (value.tag != ONO_TAG_STR || ono_string_len(value) == 0) {
    return ono_v_err(ono_system_error_value("InvalidInput", "path.fromString",
                                           value, EINVAL,
                                           "path must not be empty"));
  }
  if (ono_string_has_nul(value)) {
    return ono_v_err(ono_system_error_value("InvalidInput", "path.fromString",
                                           value, EINVAL,
                                           "path must not contain NUL"));
  }
  return ono_v_ok(ono_path_record(value));
}

OnoVal ono_posix_path_display(OnoVal path) {
  return ono_path_string(path);
}

OnoVal ono_posix_path_join(OnoVal base, OnoVal child) {
  OnoVal base_string = ono_path_string(base);
  OnoVal child_string = ono_path_string(child);
  const char *base_bytes = ono_as_cstr(base_string);
  const char *child_bytes = ono_as_cstr(child_string);
  size_t base_length = (size_t)ono_string_len(base_string);
  size_t child_length = (size_t)ono_string_len(child_string);
  if (child_length == 0 || child_bytes[0] == '/') {
    return ono_v_err(ono_system_error_value("InvalidInput", "path.join",
                                           child_string, EINVAL,
                                           "child path must be relative and non-empty"));
  }
  bool separator = base_length > 0 && base_bytes[base_length - 1] != '/';
  if (base_length > SIZE_MAX - child_length - (separator ? 1u : 0u)) {
    return ono_system_limit_result("path.join", child_string, "joined path is too large");
  }
  size_t length = base_length + child_length + (separator ? 1u : 0u);
  char *joined = malloc(length == 0 ? 1 : length);
  if (!joined) return ono_system_limit_result("path.join", child_string, "out of memory joining path");
  memcpy(joined, base_bytes, base_length);
  size_t offset = base_length;
  if (separator) joined[offset++] = '/';
  memcpy(joined + offset, child_bytes, child_length);
  OnoVal result = ono_path_record(ono_v_str(joined, (int64_t)length));
  free(joined);
  return ono_v_ok(result);
}

OnoVal ono_posix_path_current_directory(OnoVal unused) {
  (void)unused;
  char *directory = getcwd(NULL, 0);
  if (!directory) return ono_system_errno_result("path.currentDirectory", ono_v_unit(), errno);
  OnoVal result = ono_path_record(ono_v_str(directory, (int64_t)strlen(directory)));
  free(directory);
  return ono_v_ok(result);
}

static OnoVal ono_file_handle(const char *constructor, int descriptor) {
  const char *keys[1] = {"descriptor"};
  OnoVal vals[1] = {ono_v_int(descriptor)};
  return ono_v_rec(constructor, keys, vals, 1);
}

static OnoVal ono_fs_open(OnoVal path, int flags, const char *operation,
                          const char *constructor) {
  OnoVal path_string = ono_path_string(path);
  int descriptor = open(ono_as_cstr(path_string), flags, 0666);
  if (descriptor < 0) return ono_system_errno_result(operation, path_string, errno);
  return ono_v_ok(ono_file_handle(constructor, descriptor));
}

OnoVal ono_posix_fs_open_read(OnoVal path) {
  return ono_fs_open(path, O_RDONLY, "fs.openRead", "Reading");
}

OnoVal ono_posix_fs_create_write(OnoVal path) {
  return ono_fs_open(path, O_WRONLY | O_CREAT | O_TRUNC, "fs.createWrite", "Writing");
}

OnoVal ono_posix_fs_append_write(OnoVal path) {
  return ono_fs_open(path, O_WRONLY | O_CREAT | O_APPEND, "fs.appendWrite", "Writing");
}

static OnoVal ono_read_step(const char *constructor, OnoVal file, OnoVal bytes,
                            OnoVal error) {
  if (strcmp(constructor, "ReadChunk") == 0) {
    const char *keys[2] = {"file", "bytes"};
    OnoVal vals[2] = {file, bytes};
    return ono_v_rec(constructor, keys, vals, 2);
  }
  if (strcmp(constructor, "ReadFailed") == 0) {
    const char *keys[2] = {"file", "error"};
    OnoVal vals[2] = {file, error};
    return ono_v_rec(constructor, keys, vals, 2);
  }
  const char *keys[1] = {"file"};
  OnoVal vals[1] = {file};
  return ono_v_rec("ReadEnd", keys, vals, 1);
}

OnoVal ono_posix_fs_read(OnoVal file, OnoVal maximum_bytes) {
  int64_t requested = ono_as_int(maximum_bytes);
  if (requested <= 0 || requested > 64 * 1024 * 1024) {
    OnoVal error = ono_system_error_value("InvalidInput", "fs.read", ono_v_unit(),
                                         EINVAL,
                                         "maximumBytes must be between 1 and 67108864");
    return ono_read_step("ReadFailed", file, ono_v_unit(), error);
  }
  int descriptor = (int)ono_as_int(ono_field(file, "descriptor"));
  char *buffer = malloc((size_t)requested);
  if (!buffer) {
    OnoVal error = ono_system_error_value("ResourceLimit", "fs.read", ono_v_unit(),
                                         ENOMEM, "out of memory reading file");
    return ono_read_step("ReadFailed", file, ono_v_unit(), error);
  }
  ssize_t count;
  do {
    count = read(descriptor, buffer, (size_t)requested);
  } while (count < 0 && errno == EINTR);
  if (count < 0) {
    int error_code = errno;
    free(buffer);
    return ono_read_step("ReadFailed", file, ono_v_unit(),
                         ono_system_errno_value("fs.read", ono_v_unit(), error_code));
  }
  if (count == 0) {
    free(buffer);
    return ono_read_step("ReadEnd", file, ono_v_unit(), ono_v_unit());
  }
  OnoVal bytes = ono_v_str(buffer, count);
  free(buffer);
  return ono_read_step("ReadChunk", file, bytes, ono_v_unit());
}

OnoVal ono_posix_fs_write(OnoVal file, OnoVal contents) {
  int descriptor = (int)ono_as_int(ono_field(file, "descriptor"));
  const char *bytes = ono_as_cstr(contents);
  size_t length = (size_t)ono_string_len(contents);
  size_t written = 0;
  while (written < length) {
    ssize_t count = write(descriptor, bytes + written, length - written);
    if (count < 0 && errno == EINTR) continue;
    if (count <= 0) {
      int error_code = count < 0 ? errno : EIO;
      const char *keys[3] = {"file", "bytesWritten", "error"};
      OnoVal vals[3] = {file, ono_v_int((int64_t)written),
                        ono_system_errno_value("fs.write", ono_v_unit(), error_code)};
      return ono_v_rec("WriteFailed", keys, vals, 3);
    }
    written += (size_t)count;
  }
  const char *keys[2] = {"file", "bytesWritten"};
  OnoVal vals[2] = {file, ono_v_int((int64_t)written)};
  return ono_v_rec("WriteComplete", keys, vals, 2);
}

OnoVal ono_posix_fs_close(OnoVal file) {
  int descriptor = (int)ono_as_int(ono_field(file, "descriptor"));
  if (close(descriptor) != 0) return ono_system_errno_result("fs.close", ono_v_unit(), errno);
  return ono_v_ok(ono_v_adt0("Closed"));
}

/* Generic owned byte streams. Files retain their domain-specific types until
 * explicitly transferred into this common capability layer. */
static OnoVal ono_stream_handle(const char *constructor, int descriptor) {
  const char *keys[1] = {"descriptor"};
  OnoVal vals[1] = {ono_v_int(descriptor)};
  return ono_v_rec(constructor, keys, vals, 1);
}

static int ono_stream_descriptor(OnoVal stream) {
  return (int)ono_as_int(ono_field(stream, "descriptor"));
}

static void ono_stream_set_cloexec(int descriptor) {
  int flags = fcntl(descriptor, F_GETFD);
  if (flags >= 0) (void)fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC);
}

static void ono_stream_set_nonblocking(int descriptor) {
  int flags = fcntl(descriptor, F_GETFL);
  if (flags >= 0) (void)fcntl(descriptor, F_SETFL, flags | O_NONBLOCK);
}

static void ono_stream_set_blocking(int descriptor) {
  int flags = fcntl(descriptor, F_GETFL);
  if (flags >= 0) (void)fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK);
}

static void ono_stream_disable_sigpipe(int descriptor) {
#ifdef F_SETNOSIGPIPE
  (void)fcntl(descriptor, F_SETNOSIGPIPE, 1);
#else
  (void)descriptor;
  (void)signal(SIGPIPE, SIG_IGN);
#endif
}

OnoVal ono_posix_fs_into_read_stream(OnoVal file) {
  return ono_stream_handle("StreamReading", ono_stream_descriptor(file));
}

OnoVal ono_posix_fs_into_write_stream(OnoVal file) {
  int descriptor = ono_stream_descriptor(file);
  ono_stream_disable_sigpipe(descriptor);
  return ono_stream_handle("StreamWriting", descriptor);
}

OnoVal ono_posix_stream_pipe(OnoVal unused) {
  (void)unused;
  int descriptors[2];
  if (pipe(descriptors) != 0) {
    return ono_system_errno_result("stream.pipe", ono_v_unit(), errno);
  }
  ono_stream_set_cloexec(descriptors[0]);
  ono_stream_set_cloexec(descriptors[1]);
  ono_stream_set_nonblocking(descriptors[0]);
  ono_stream_set_nonblocking(descriptors[1]);
  ono_stream_disable_sigpipe(descriptors[1]);
  const char *keys[2] = {"read", "write"};
  OnoVal vals[2] = {
    ono_stream_handle("StreamReading", descriptors[0]),
    ono_stream_handle("StreamWriting", descriptors[1]),
  };
  return ono_v_ok(ono_v_rec("Pipe", keys, vals, 2));
}

static OnoVal ono_stream_duplicate(OnoVal stream, const char *constructor,
                                   const char *result_constructor,
                                   const char *operation) {
  int duplicate = dup(ono_stream_descriptor(stream));
  if (duplicate < 0) {
    const char *keys[2] = {"stream", "error"};
    OnoVal vals[2] = {stream, ono_system_errno_value(operation, ono_v_unit(), errno)};
    return ono_v_rec(strcmp(constructor, "StreamReading") == 0
                       ? "DuplicateReadFailed" : "DuplicateWriteFailed",
                     keys, vals, 2);
  }
  ono_stream_set_cloexec(duplicate);
  if (strcmp(constructor, "StreamWriting") == 0) ono_stream_disable_sigpipe(duplicate);
  const char *keys[2] = {"original", "duplicate"};
  OnoVal vals[2] = {stream, ono_stream_handle(constructor, duplicate)};
  return ono_v_rec(result_constructor, keys, vals, 2);
}

OnoVal ono_posix_stream_duplicate_read(OnoVal stream) {
  return ono_stream_duplicate(stream, "StreamReading", "DuplicatedRead",
                              "stream.duplicateRead");
}

OnoVal ono_posix_stream_duplicate_write(OnoVal stream) {
  return ono_stream_duplicate(stream, "StreamWriting", "DuplicatedWrite",
                              "stream.duplicateWrite");
}

static OnoVal ono_stream_read_step(const char *constructor, OnoVal stream,
                                   OnoVal bytes, OnoVal error) {
  if (strcmp(constructor, "StreamData") == 0) {
    const char *keys[2] = {"stream", "bytes"};
    OnoVal vals[2] = {stream, bytes};
    return ono_v_rec(constructor, keys, vals, 2);
  }
  if (strcmp(constructor, "StreamReadFailed") == 0) {
    const char *keys[2] = {"stream", "error"};
    OnoVal vals[2] = {stream, error};
    return ono_v_rec(constructor, keys, vals, 2);
  }
  const char *keys[1] = {"stream"};
  OnoVal vals[1] = {stream};
  return ono_v_rec(constructor, keys, vals, 1);
}

OnoVal ono_posix_stream_read(OnoVal stream, OnoVal maximum_bytes) {
  int64_t maximum = ono_as_int(maximum_bytes);
  if (maximum <= 0 || maximum > 64 * 1024 * 1024) {
    return ono_stream_read_step(
      "StreamReadFailed", stream, ono_v_unit(),
      ono_system_error_value("InvalidInput", "stream.read", ono_v_unit(), EINVAL,
                             "maximumBytes must be between 1 and 67108864"));
  }
  char *buffer = malloc((size_t)maximum);
  if (!buffer) {
    return ono_stream_read_step(
      "StreamReadFailed", stream, ono_v_unit(),
      ono_system_error_value("ResourceLimit", "stream.read", ono_v_unit(), ENOMEM,
                             "out of memory reading stream"));
  }
  ssize_t count;
  do {
    count = read(ono_stream_descriptor(stream), buffer, (size_t)maximum);
  } while (count < 0 && errno == EINTR);
  if (count > 0) {
    OnoVal bytes = ono_v_str(buffer, count);
    free(buffer);
    return ono_stream_read_step("StreamData", stream, bytes, ono_v_unit());
  }
  free(buffer);
  if (count == 0) return ono_stream_read_step("StreamEnd", stream, ono_v_unit(), ono_v_unit());
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    return ono_stream_read_step("StreamReadWouldBlock", stream, ono_v_unit(), ono_v_unit());
  }
  return ono_stream_read_step("StreamReadFailed", stream, ono_v_unit(),
                              ono_system_errno_value("stream.read", ono_v_unit(), errno));
}

OnoVal ono_posix_stream_write(OnoVal stream, OnoVal contents) {
  const char *bytes = ono_as_cstr(contents);
  size_t length = (size_t)ono_string_len(contents);
  ssize_t count;
  do {
    count = write(ono_stream_descriptor(stream), bytes, length);
  } while (count < 0 && errno == EINTR);
  if (count >= 0) {
    const char *keys[2] = {"stream", "bytesWritten"};
    OnoVal vals[2] = {stream, ono_v_int(count)};
    return ono_v_rec("StreamWriteProgress", keys, vals, 2);
  }
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    const char *keys[1] = {"stream"};
    OnoVal vals[1] = {stream};
    return ono_v_rec("StreamWriteWouldBlock", keys, vals, 1);
  }
  const char *keys[2] = {"stream", "error"};
  OnoVal vals[2] = {stream, ono_system_errno_value("stream.write", ono_v_unit(), errno)};
  return ono_v_rec("StreamWriteFailed", keys, vals, 2);
}

OnoVal ono_posix_stream_close(OnoVal stream) {
  int descriptor = ono_stream_descriptor(stream);
  if (close(descriptor) == 0) return ono_v_adt0("StreamClosed");
  const char *keys[1] = {"error"};
  OnoVal vals[1] = {ono_system_errno_value("stream.close", ono_v_unit(), errno)};
  return ono_v_rec("StreamCloseFailed", keys, vals, 1);
}

OnoVal ono_posix_stream_wait(OnoVal stream, OnoVal interest, OnoVal timeout) {
  bool writing = ono_is_tag(interest, "WritableInterest");
  int64_t milliseconds = ono_as_int(ono_field(timeout, "milliseconds"));
  if (milliseconds < 0 || milliseconds > 24 * 60 * 60 * 1000) {
    const char *keys[2] = {"stream", "error"};
    OnoVal vals[2] = {
      stream,
      ono_system_error_value("InvalidInput", "stream.wait", ono_v_unit(), EINVAL,
                             "timeout must be between 0 and 86400000 milliseconds"),
    };
    return ono_v_rec(writing ? "WriteStreamWaitFailed" : "ReadStreamWaitFailed",
                     keys, vals, 2);
  }
  short events = writing ? POLLOUT : POLLIN;
  struct pollfd descriptor = {ono_stream_descriptor(stream), events, 0};
  int result;
  do {
    result = poll(&descriptor, 1, (int)milliseconds);
  } while (result < 0 && errno == EINTR);
  if (result > 0) {
    const char *keys[1] = {"stream"};
    OnoVal vals[1] = {stream};
    return ono_v_rec(writing ? "WriteStreamReady" : "ReadStreamReady", keys, vals, 1);
  }
  if (result == 0) {
    const char *keys[1] = {"stream"};
    OnoVal vals[1] = {stream};
    return ono_v_rec(writing ? "WriteStreamWaitTimedOut" : "ReadStreamWaitTimedOut",
                     keys, vals, 1);
  }
  const char *keys[2] = {"stream", "error"};
  OnoVal vals[2] = {stream, ono_system_errno_value("stream.wait", ono_v_unit(), errno)};
  return ono_v_rec(writing ? "WriteStreamWaitFailed" : "ReadStreamWaitFailed",
                   keys, vals, 2);
}

static bool ono_valid_utf8(const unsigned char *bytes, size_t length) {
  size_t i = 0;
  while (i < length) {
    unsigned char first = bytes[i++];
    if (first <= 0x7f) continue;
    unsigned int codepoint;
    size_t continuation;
    if (first >= 0xc2 && first <= 0xdf) {
      codepoint = first & 0x1f; continuation = 1;
    } else if (first >= 0xe0 && first <= 0xef) {
      codepoint = first & 0x0f; continuation = 2;
    } else if (first >= 0xf0 && first <= 0xf4) {
      codepoint = first & 0x07; continuation = 3;
    } else {
      return false;
    }
    if (continuation > length - i) return false;
    for (size_t j = 0; j < continuation; j++) {
      unsigned char next = bytes[i++];
      if ((next & 0xc0) != 0x80) return false;
      codepoint = (codepoint << 6) | (next & 0x3f);
    }
    if ((continuation == 2 && codepoint < 0x800)
        || (continuation == 3 && codepoint < 0x10000)
        || codepoint > 0x10ffff
        || (codepoint >= 0xd800 && codepoint <= 0xdfff)) return false;
  }
  return true;
}

static OnoVal ono_fs_read_bounded(OnoVal path, OnoVal maximum_bytes,
                                  bool require_utf8) {
  OnoVal path_string = ono_path_string(path);
  int64_t maximum = ono_as_int(maximum_bytes);
  const char *operation = require_utf8 ? "fs.readTextBounded" : "fs.readBytesBounded";
  if (maximum < 0 || maximum > 64 * 1024 * 1024) {
    return ono_v_err(ono_system_error_value("InvalidInput", operation, path_string,
                                           EINVAL,
                                           "maximumBytes must be between 0 and 67108864"));
  }
  int descriptor = open(ono_as_cstr(path_string), O_RDONLY);
  if (descriptor < 0) return ono_system_errno_result(operation, path_string, errno);
  struct stat status;
  if (fstat(descriptor, &status) != 0) {
    int error_code = errno; close(descriptor);
    return ono_system_errno_result(operation, path_string, error_code);
  }
  if (!S_ISREG(status.st_mode)) {
    close(descriptor);
    return ono_v_err(ono_system_error_value("Unsupported", operation, path_string,
                                           0, "bounded whole-file reads require a regular file"));
  }
  if (status.st_size < 0 || status.st_size > maximum) {
    close(descriptor);
    return ono_system_limit_result(operation, path_string, "file exceeds maximumBytes");
  }
  size_t capacity = (size_t)maximum + 1;
  char *buffer = malloc(capacity == 0 ? 1 : capacity);
  if (!buffer) {
    close(descriptor);
    return ono_system_limit_result(operation, path_string, "out of memory reading file");
  }
  size_t length = 0;
  while (length < capacity) {
    ssize_t count = read(descriptor, buffer + length, capacity - length);
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) {
      int error_code = errno; free(buffer); close(descriptor);
      return ono_system_errno_result(operation, path_string, error_code);
    }
    if (count == 0) break;
    length += (size_t)count;
  }
  close(descriptor);
  if (length > (size_t)maximum) {
    free(buffer);
    return ono_system_limit_result(operation, path_string, "file grew beyond maximumBytes while reading");
  }
  if (require_utf8 && !ono_valid_utf8((const unsigned char *)buffer, length)) {
    free(buffer);
    return ono_v_err(ono_system_error_value("InvalidData", operation, path_string,
                                           EILSEQ, "file is not valid UTF-8"));
  }
  OnoVal result = ono_v_str(buffer, (int64_t)length);
  free(buffer);
  return ono_v_ok(result);
}

OnoVal ono_posix_fs_read_bytes_bounded(OnoVal path, OnoVal maximum_bytes) {
  return ono_fs_read_bounded(path, maximum_bytes, false);
}

OnoVal ono_posix_fs_read_text_bounded(OnoVal path, OnoVal maximum_bytes) {
  return ono_fs_read_bounded(path, maximum_bytes, true);
}
void ono_set_argv(int argc, char **argv) {
  g_argc = argc;
  g_argv = argv;
}

#include <pthread.h>
#include <sys/resource.h>

typedef OnoVal (*OnoEntry)(void);
static OnoEntry g_entry;
static int g_main_code;

static void *ono_main_thread(void *arg) {
  (void)arg;
  OnoVal r = g_entry();
  g_main_code = ono_main_exit_code(r);
  return NULL;
}

int ono_run_main(OnoVal (*entry)(void)) {
  g_entry = entry;
  g_main_code = 1;
  /* Prefer raising main-thread stack via setrlimit (more reliable than
     pthread stacksize on some Darwin configs). */
  struct rlimit rl;
  if (getrlimit(RLIMIT_STACK, &rl) == 0) {
    /* Deep Ono recursion (lex/parse/emit) needs a very large stack. */
    rlim_t want = 256ull * 1024ull * 1024ull;
    if (rl.rlim_cur < want) {
      rl.rlim_cur = want;
      if (rl.rlim_max < want) rl.rlim_max = want;
      setrlimit(RLIMIT_STACK, &rl);
    }
  }
  pthread_attr_t attr;
  pthread_t thr;
  pthread_attr_init(&attr);
  size_t stack = 256ull * 1024ull * 1024ull;
  if (pthread_attr_setstacksize(&attr, stack) != 0) {
    pthread_attr_destroy(&attr);
    OnoVal r = entry();
    return ono_main_exit_code(r);
  }
  if (pthread_create(&thr, &attr, ono_main_thread, NULL) != 0) {
    pthread_attr_destroy(&attr);
    OnoVal r = entry();
    return ono_main_exit_code(r);
  }
  pthread_join(thr, NULL);
  pthread_attr_destroy(&attr);
  return g_main_code;
}

OnoVal ono_posix_args(OnoVal unused) {
  (void)unused;
  if (g_argc <= 0 || !g_argv) {
    return ono_v_list(NULL, 0);
  }
  OnoVal *items = malloc(sizeof(OnoVal) * (size_t)g_argc);
  if (!items) abort();
  for (int i = 0; i < g_argc; i++) {
    const char *s = g_argv[i] ? g_argv[i] : "";
    items[i] = ono_v_str(s, (int64_t)strlen(s));
  }
  OnoVal list = ono_v_list(items, g_argc);
  free(items);
  return list;
}
OnoVal ono_posix_env_get(OnoVal name) {
  const char *v = getenv(ono_as_cstr(name));
  return v ? ono_v_some(ono_v_str(v, (int64_t)strlen(v))) : ono_v_none();
}
OnoVal ono_posix_exit(OnoVal code) {
  exit((int)ono_as_int(code));
}
OnoVal ono_posix_abort(OnoVal reason) {
  const char *message = ono_as_cstr(reason);
  fprintf(stderr, "ono process abort: %.*s\n", (int)ono_string_len(reason), message);
  fflush(stderr);
  abort();
}
OnoVal ono_posix_process_run(OnoVal cmd, OnoVal args) {
  /* Use the same file-backed transport as runWithInput. Reading two pipes in
   * sequence deadlocks when the child fills stderr while stdout remains open. */
  return ono_posix_process_run_with_input(cmd, args, ono_v_str("", 0));
}

static char *ono_read_file_all(FILE *file, size_t *out_len) {
  if (fflush(file) != 0 || fseek(file, 0, SEEK_END) != 0) return NULL;
  long end = ftell(file);
  if (end < 0 || fseek(file, 0, SEEK_SET) != 0) return NULL;
  size_t len = (size_t)end;
  char *buf = malloc(len + 1);
  if (!buf) abort();
  size_t read_len = fread(buf, 1, len, file);
  if (read_len != len && ferror(file)) {
    free(buf);
    return NULL;
  }
  buf[read_len] = 0;
  *out_len = read_len;
  return buf;
}

OnoVal ono_posix_process_run_with_input(OnoVal cmd, OnoVal args, OnoVal input) {
  /* Anonymous files make the all-input/all-output contract deadlock-free even
   * when either stream is larger than the host's pipe capacity. */
  const char *c = ono_as_cstr(cmd);
  const char *input_s = ono_as_cstr(input);
  size_t input_len = (size_t)ono_string_len(input);
  int64_t alen = ono_list_len(args);
  if (alen < 0) alen = 0;
  char **argv = calloc((size_t)alen + 2, sizeof(char *));
  if (!argv) abort();
  argv[0] = (char *)c;
  for (int64_t i = 0; i < alen; i++) {
    argv[i + 1] = (char *)ono_as_cstr(ono_list_get(args, i));
  }
  argv[alen + 1] = NULL;

  FILE *input_file = tmpfile();
  FILE *output_file = tmpfile();
  FILE *error_file = tmpfile();
  if (!input_file || !output_file || !error_file) {
    if (input_file) fclose(input_file);
    if (output_file) fclose(output_file);
    if (error_file) fclose(error_file);
    free(argv);
    return ono_io_err("cannot create process input/output storage");
  }
  if (fwrite(input_s, 1, input_len, input_file) != input_len
      || fflush(input_file) != 0 || fseek(input_file, 0, SEEK_SET) != 0) {
    fclose(input_file);
    fclose(output_file);
    fclose(error_file);
    free(argv);
    return ono_io_err("cannot prepare process stdin");
  }

  pid_t pid = fork();
  if (pid < 0) {
    fclose(input_file);
    fclose(output_file);
    fclose(error_file);
    free(argv);
    return ono_io_err("fork failed");
  }
  if (pid == 0) {
    if (dup2(fileno(input_file), STDIN_FILENO) < 0
        || dup2(fileno(output_file), STDOUT_FILENO) < 0
        || dup2(fileno(error_file), STDERR_FILENO) < 0) {
      _exit(126);
    }
    fclose(input_file);
    fclose(output_file);
    fclose(error_file);
    execvp(c, argv);
    _exit(127);
  }
  free(argv);
  fclose(input_file);

  int status = 0;
  if (waitpid(pid, &status, 0) < 0) {
    fclose(output_file);
    fclose(error_file);
    return ono_io_err("waitpid failed");
  }
  size_t out_len = 0, err_len = 0;
  char *out_s = ono_read_file_all(output_file, &out_len);
  char *err_s = ono_read_file_all(error_file, &err_len);
  fclose(output_file);
  fclose(error_file);
  if (!out_s || !err_s) {
    free(out_s);
    free(err_s);
    return ono_io_err("cannot read process output");
  }

  int ec = 0;
  if (WIFEXITED(status)) ec = WEXITSTATUS(status);
  else if (WIFSIGNALED(status)) ec = 128 + WTERMSIG(status);
  else ec = 1;
  OnoVal fields[3];
  const char *keys[3] = {"exitCode", "stdout", "stderr"};
  fields[0] = ono_v_int(ec);
  fields[1] = ono_v_str(out_s, (int64_t)out_len);
  fields[2] = ono_v_str(err_s, (int64_t)err_len);
  free(out_s);
  free(err_s);
  return ono_v_ok(ono_v_rec("RunResult", keys, fields, 3));
}

/* Spawn with inherited stdio (no capture). Returns Ok(RunResult) with empty
 * stdout/stderr strings and the child exit code — for shebang / `ono run`. */
OnoVal ono_posix_process_run_inherit(OnoVal cmd, OnoVal args) {
  const char *c = ono_as_cstr(cmd);
  int64_t alen = ono_list_len(args);
  if (alen < 0) alen = 0;
  char **argv = calloc((size_t)alen + 2, sizeof(char *));
  if (!argv) abort();
  argv[0] = (char *)c;
  for (int64_t i = 0; i < alen; i++) {
    argv[i + 1] = (char *)ono_as_cstr(ono_list_get(args, i));
  }
  argv[alen + 1] = NULL;
  pid_t pid = fork();
  if (pid < 0) {
    free(argv);
    return ono_io_err("fork failed");
  }
  if (pid == 0) {
    execvp(c, argv);
    _exit(127);
  }
  free(argv);
  int status = 0;
  if (waitpid(pid, &status, 0) < 0) {
    return ono_io_err("waitpid failed");
  }
  int ec = 0;
  if (WIFEXITED(status)) ec = WEXITSTATUS(status);
  else if (WIFSIGNALED(status)) ec = 128 + WTERMSIG(status);
  else ec = 1;
  OnoVal fields[3];
  const char *keys[3] = {"exitCode", "stdout", "stderr"};
  fields[0] = ono_v_int(ec);
  fields[1] = ono_v_str("", 0);
  fields[2] = ono_v_str("", 0);
  return ono_v_ok(ono_v_rec("RunResult", keys, fields, 3));
}

/* Validated process-domain values. Their Ono constructors have private
 * payloads, so all instances originate at these boundary checks. */
OnoVal ono_posix_process_program_search(OnoVal name) {
  if (name.tag != ONO_TAG_STR || ono_string_len(name) == 0
      || ono_string_has_nul(name)
      || memchr(ono_as_cstr(name), '/', (size_t)ono_string_len(name)) != NULL) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", "process.searchPath", name, EINVAL,
      "executable name must be non-empty, contain no NUL, and contain no path separator"));
  }
  const char *keys[1] = {"name"};
  OnoVal vals[1] = {name};
  return ono_v_ok(ono_v_rec("SearchPath", keys, vals, 1));
}

static OnoVal ono_exit_status_value(int status);

OnoVal ono_posix_process_argument(OnoVal value) {
  if (value.tag != ONO_TAG_STR || ono_string_has_nul(value)) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", "process.argument", value, EINVAL,
      "process argument must be a string containing no NUL"));
  }
  const char *keys[1] = {"value"};
  OnoVal vals[1] = {value};
  return ono_v_ok(ono_v_rec("Argument", keys, vals, 1));
}

OnoVal ono_posix_process_environment_variable(OnoVal name, OnoVal value) {
  bool invalid_name = name.tag != ONO_TAG_STR || ono_string_len(name) == 0
    || ono_string_has_nul(name)
    || memchr(ono_as_cstr(name), '=', (size_t)ono_string_len(name)) != NULL;
  if (invalid_name || value.tag != ONO_TAG_STR || ono_string_has_nul(value)) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", "process.environmentVariable", name, EINVAL,
      "environment name must be non-empty and contain neither NUL nor '='; value must contain no NUL"));
  }
  const char *keys[2] = {"name", "value"};
  OnoVal vals[2] = {name, value};
  return ono_v_ok(ono_v_rec("EnvironmentVariable", keys, vals, 2));
}

static OnoVal ono_process_id(pid_t pid) {
  const char *keys[1] = {"value"};
  OnoVal vals[1] = {ono_v_int((int64_t)pid)};
  return ono_v_rec("ProcessId", keys, vals, 1);
}

static OnoVal ono_process_handle(const char *constructor, pid_t pid) {
  const char *keys[1] = {"pid"};
  OnoVal vals[1] = {ono_v_int((int64_t)pid)};
  return ono_v_rec(constructor, keys, vals, 1);
}

static pid_t ono_process_pid(OnoVal process) {
  return (pid_t)ono_as_int(ono_field(process, "pid"));
}

static void ono_spawn_discard_request_streams(OnoVal request) {
  OnoVal standard_io = ono_field(request, "standardIo");
  OnoVal sources[3] = {
    ono_field(standard_io, "stdin"),
    ono_field(standard_io, "stdout"),
    ono_field(standard_io, "stderr"),
  };
  int closed[3] = {-1, -1, -1};
  size_t closed_count = 0;
  for (size_t i = 0; i < 3; i++) {
    if (!ono_is_tag(sources[i], "ReadFrom") && !ono_is_tag(sources[i], "WriteTo")) {
      continue;
    }
    int descriptor = ono_stream_descriptor(ono_field(sources[i], "stream"));
    bool duplicate = false;
    for (size_t j = 0; j < closed_count; j++) {
      if (closed[j] == descriptor) duplicate = true;
    }
    if (!duplicate) {
      (void)close(descriptor);
      closed[closed_count++] = descriptor;
    }
  }
}

static char **ono_spawn_environment(OnoVal environment, size_t *count_out,
                                    int *error_out) {
  *count_out = 0;
  *error_out = 0;
  if (ono_is_tag(environment, "InheritEnvironment")) return environ;
  OnoVal variables = ono_field(environment, "variables");
  int64_t count = ono_list_len(variables);
  if (count < 0 || count > 65535) {
    *error_out = E2BIG;
    return NULL;
  }
  char **result = calloc((size_t)count + 1, sizeof(char *));
  if (!result) {
    *error_out = ENOMEM;
    return NULL;
  }
  for (int64_t i = 0; i < count; i++) {
    OnoVal variable = ono_list_get(variables, i);
    OnoVal name = ono_field(variable, "name");
    OnoVal value = ono_field(variable, "value");
    size_t name_length = (size_t)ono_string_len(name);
    size_t value_length = (size_t)ono_string_len(value);
    if (name_length > SIZE_MAX - value_length - 2) {
      *error_out = E2BIG;
      break;
    }
    result[i] = malloc(name_length + value_length + 2);
    if (!result[i]) {
      *error_out = ENOMEM;
      break;
    }
    memcpy(result[i], ono_as_cstr(name), name_length);
    result[i][name_length] = '=';
    memcpy(result[i] + name_length + 1, ono_as_cstr(value), value_length);
    result[i][name_length + value_length + 1] = '\0';
    *count_out = (size_t)i + 1;
  }
  if (*error_out != 0) {
    for (size_t i = 0; i < *count_out; i++) free(result[i]);
    free(result);
    return NULL;
  }
  return result;
}

static void ono_spawn_free_environment(char **environment, size_t count,
                                       bool inherited) {
  if (inherited || !environment) return;
  for (size_t i = 0; i < count; i++) free(environment[i]);
  free(environment);
}

OnoVal ono_posix_process_spawn(OnoVal request) {
  OnoVal command = ono_field(request, "command");
  OnoVal program = ono_field(command, "program");
  OnoVal arguments = ono_field(command, "arguments");
  OnoVal executable_value = ono_is_tag(program, "SearchPath")
    ? ono_field(program, "name")
    : ono_path_string(ono_field(program, "path"));
  bool search_path = ono_is_tag(program, "SearchPath");
  int64_t argument_count = ono_list_len(arguments);
  if (argument_count < 0 || argument_count > 65535) {
    ono_spawn_discard_request_streams(request);
    return ono_system_limit_result("process.spawn", executable_value,
                                   "too many process arguments");
  }
  char **argv = calloc((size_t)argument_count + 2, sizeof(char *));
  if (!argv) {
    ono_spawn_discard_request_streams(request);
    return ono_system_limit_result("process.spawn", executable_value,
                                   "out of memory preparing arguments");
  }
  argv[0] = (char *)ono_as_cstr(executable_value);
  for (int64_t i = 0; i < argument_count; i++) {
    OnoVal argument = ono_list_get(arguments, i);
    argv[i + 1] = (char *)ono_as_cstr(ono_field(argument, "value"));
  }

  OnoVal environment_value = ono_field(request, "environment");
  bool inherited_environment = ono_is_tag(environment_value, "InheritEnvironment");
  size_t environment_count = 0;
  int preparation_error = 0;
  char **environment = ono_spawn_environment(environment_value, &environment_count,
                                             &preparation_error);
  if (!environment) {
    ono_spawn_discard_request_streams(request);
    free(argv);
    return ono_system_errno_result("process.spawn.environment", executable_value,
                                   preparation_error);
  }

  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attributes;
  int action_error = posix_spawn_file_actions_init(&actions);
  int attribute_error = action_error == 0 ? posix_spawnattr_init(&attributes) : 0;
  if (action_error != 0 || attribute_error != 0) {
    if (action_error == 0) posix_spawn_file_actions_destroy(&actions);
    ono_spawn_free_environment(environment, environment_count, inherited_environment);
    ono_spawn_discard_request_streams(request);
    free(argv);
    return ono_system_errno_result("process.spawn", executable_value,
                                   action_error != 0 ? action_error : attribute_error);
  }

  OnoVal standard_io = ono_field(request, "standardIo");
  OnoVal sources[3] = {
    ono_field(standard_io, "stdin"),
    ono_field(standard_io, "stdout"),
    ono_field(standard_io, "stderr"),
  };
  for (int target = 0; target < 3 && action_error == 0; target++) {
    OnoVal source = sources[target];
    bool inherit = target == 0 ? ono_is_tag(source, "InheritInput")
                               : ono_is_tag(source, "InheritOutput");
    bool null_device = target == 0 ? ono_is_tag(source, "ClosedInput")
                                   : ono_is_tag(source, "DiscardOutput");
    if (inherit) continue;
    if (null_device) {
      action_error = posix_spawn_file_actions_addopen(
        &actions, target, "/dev/null", target == 0 ? O_RDONLY : O_WRONLY, 0);
      continue;
    }
    OnoVal stream = ono_field(source, "stream");
    int descriptor = ono_stream_descriptor(stream);
    ono_stream_set_blocking(descriptor);
    if (descriptor != target) {
      action_error = posix_spawn_file_actions_adddup2(&actions, descriptor, target);
      if (action_error == 0) {
        action_error = posix_spawn_file_actions_addclose(&actions, descriptor);
      }
    } else {
      int descriptor_flags = fcntl(descriptor, F_GETFD);
      if (descriptor_flags < 0
          || fcntl(descriptor, F_SETFD, descriptor_flags & ~FD_CLOEXEC) < 0) {
        action_error = errno;
      }
    }
  }

  OnoVal directory = ono_field(request, "workingDirectory");
  if (action_error == 0 && ono_is_tag(directory, "AtDirectory")) {
#ifdef __APPLE__
    OnoVal path = ono_path_string(ono_field(directory, "path"));
    action_error = posix_spawn_file_actions_addchdir_np(&actions, ono_as_cstr(path));
#else
    action_error = ENOTSUP;
#endif
  }

  OnoVal family = ono_field(request, "family");
  bool new_group = ono_is_tag(family, "NewProcessGroup");
  short flags = 0;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
  flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
  if (new_group) {
    flags |= POSIX_SPAWN_SETPGROUP;
    if (action_error == 0) action_error = posix_spawnattr_setpgroup(&attributes, 0);
  }
  if (action_error == 0) action_error = posix_spawnattr_setflags(&attributes, flags);

  pid_t pid = -1;
  int spawn_error = action_error;
  if (spawn_error == 0) {
    spawn_error = search_path
      ? posix_spawnp(&pid, ono_as_cstr(executable_value), &actions, &attributes,
                     argv, environment)
      : posix_spawn(&pid, ono_as_cstr(executable_value), &actions, &attributes,
                    argv, environment);
  }
  ono_spawn_discard_request_streams(request);
  posix_spawn_file_actions_destroy(&actions);
  posix_spawnattr_destroy(&attributes);
  ono_spawn_free_environment(environment, environment_count, inherited_environment);
  free(argv);
  if (spawn_error != 0) {
    return ono_system_errno_result("process.spawn", executable_value, spawn_error);
  }

  OnoVal process = ono_process_handle(new_group ? "ManagedGroup" : "ManagedChild", pid);
  const char *keys[2] = {"process", "id"};
  OnoVal vals[2] = {process, ono_process_id(pid)};
  return ono_v_ok(ono_v_rec("Spawned", keys, vals, 2));
}

OnoVal ono_posix_process_wait(OnoVal process, OnoVal mode) {
  pid_t pid = ono_process_pid(process);
  int status = 0;
  int options = ono_is_tag(mode, "CheckWithoutBlocking") ? WNOHANG : 0;
  pid_t result;
  do {
    result = waitpid(pid, &status, options);
  } while (result < 0 && errno == EINTR && options == 0);
  if (result == 0) {
    const char *keys[1] = {"process"};
    OnoVal vals[1] = {process};
    return ono_v_rec("StillRunning", keys, vals, 1);
  }
  if (result == pid) {
    const char *keys[1] = {"status"};
    OnoVal vals[1] = {ono_exit_status_value(status)};
    return ono_v_rec("Finished", keys, vals, 1);
  }
  const char *keys[2] = {"process", "error"};
  OnoVal vals[2] = {process, ono_system_errno_value("process.wait", ono_v_unit(), errno)};
  return ono_v_rec("WaitFailed", keys, vals, 2);
}

OnoVal ono_posix_process_signal(OnoVal process, OnoVal signal_value) {
  int native_signal = ono_is_tag(signal_value, "Interrupt") ? SIGINT
    : ono_is_tag(signal_value, "RequestTermination") ? SIGTERM : SIGKILL;
  pid_t pid = ono_process_pid(process);
  pid_t target = ono_is_tag(process, "ManagedGroup") ? -pid : pid;
  if (kill(target, native_signal) == 0) {
    const char *keys[1] = {"process"};
    OnoVal vals[1] = {process};
    return ono_v_rec("ControlAccepted", keys, vals, 1);
  }
  const char *keys[2] = {"process", "error"};
  OnoVal vals[2] = {process, ono_system_errno_value("process.signal", ono_v_unit(), errno)};
  return ono_v_rec("ControlFailed", keys, vals, 2);
}

static void *ono_detached_process_reaper(void *context) {
  pid_t pid = *(pid_t *)context;
  free(context);
  int status = 0;
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
  return NULL;
}

OnoVal ono_posix_process_detach(OnoVal process) {
  pid_t pid = ono_process_pid(process);
  pid_t *context = malloc(sizeof(pid_t));
  if (!context) {
    const char *keys[2] = {"process", "error"};
    OnoVal vals[2] = {
      process,
      ono_system_error_value("ResourceLimit", "process.detach", ono_v_unit(),
                             ENOMEM, "cannot allocate detached-process reaper"),
    };
    return ono_v_rec("DetachFailed", keys, vals, 2);
  }
  *context = pid;
  pthread_attr_t attributes;
  int error_code = pthread_attr_init(&attributes);
  bool attributes_initialized = error_code == 0;
  if (error_code == 0) {
    error_code = pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
  }
  pthread_t thread;
  if (error_code == 0) {
    error_code = pthread_create(&thread, &attributes, ono_detached_process_reaper, context);
  }
  if (attributes_initialized) (void)pthread_attr_destroy(&attributes);
  if (error_code != 0) {
    free(context);
    const char *keys[2] = {"process", "error"};
    OnoVal vals[2] = {
      process,
      ono_system_error_value(ono_error_kind_for_errno(error_code), "process.detach",
                             ono_v_unit(), error_code, strerror(error_code)),
    };
    return ono_v_rec("DetachFailed", keys, vals, 2);
  }
  const char *keys[1] = {"id"};
  OnoVal vals[1] = {ono_process_id(pid)};
  return ono_v_rec("Detached", keys, vals, 1);
}

static int64_t ono_clock_milliseconds(clockid_t clock_id) {
  struct timespec now;
  if (clock_gettime(clock_id, &now) != 0) return -1;
  return (int64_t)now.tv_sec * 1000 + (int64_t)now.tv_nsec / 1000000;
}

static char *ono_read_file_prefix(FILE *file, size_t maximum, size_t *out_length) {
  if (fflush(file) != 0 || fseek(file, 0, SEEK_END) != 0) return NULL;
  long end = ftell(file);
  if (end < 0 || fseek(file, 0, SEEK_SET) != 0) return NULL;
  size_t length = (size_t)end < maximum ? (size_t)end : maximum;
  char *buffer = malloc(length == 0 ? 1 : length);
  if (!buffer) return NULL;
  size_t read_length = fread(buffer, 1, length, file);
  if (read_length != length && ferror(file)) {
    free(buffer);
    return NULL;
  }
  *out_length = read_length;
  return buffer;
}

static OnoVal ono_exit_status_value(int status) {
  const char *keys[1];
  OnoVal vals[1];
  if (WIFEXITED(status)) {
    keys[0] = "code";
    vals[0] = ono_v_int(WEXITSTATUS(status));
    return ono_v_rec("Exited", keys, vals, 1);
  }
  keys[0] = "signal";
  vals[0] = ono_v_int(WIFSIGNALED(status) ? WTERMSIG(status) : 0);
  return ono_v_rec("Signaled", keys, vals, 1);
}

static OnoVal ono_completed_capture(int status, OnoVal stdout_bytes,
                                    OnoVal stderr_bytes) {
  const char *capture_keys[3] = {"status", "stdout", "stderr"};
  OnoVal capture_vals[3] = {ono_exit_status_value(status), stdout_bytes, stderr_bytes};
  OnoVal capture = ono_v_rec("Capture", capture_keys, capture_vals, 3);
  const char *keys[1] = {"capture"};
  OnoVal vals[1] = {capture};
  return ono_v_rec("Completed", keys, vals, 1);
}

static OnoVal ono_limited_capture(const char *limit, OnoVal stdout_bytes,
                                  OnoVal stderr_bytes) {
  const char *keys[3] = {"limit", "stdout", "stderr"};
  OnoVal vals[3] = {ono_v_adt0(limit), stdout_bytes, stderr_bytes};
  return ono_v_rec("LimitExceeded", keys, vals, 3);
}

OnoVal ono_posix_process_run_bounded(OnoVal cmd, OnoVal args, OnoVal input,
                                      OnoVal timeout_milliseconds,
                                      OnoVal maximum_stdout_bytes,
                                      OnoVal maximum_stderr_bytes) {
  int64_t timeout = ono_as_int(timeout_milliseconds);
  int64_t stdout_limit = ono_as_int(maximum_stdout_bytes);
  int64_t stderr_limit = ono_as_int(maximum_stderr_bytes);
  if (cmd.tag != ONO_TAG_STR || ono_string_len(cmd) == 0 || ono_string_has_nul(cmd)) {
    return ono_v_err(ono_system_error_value("InvalidInput", "process.runBounded", cmd,
                                           EINVAL, "command must be non-empty and contain no NUL"));
  }
  if (timeout <= 0 || timeout > 24 * 60 * 60 * 1000) {
    return ono_v_err(ono_system_error_value("InvalidInput", "process.runBounded", cmd,
                                           EINVAL,
                                           "timeoutMilliseconds must be between 1 and 86400000"));
  }
  if (stdout_limit < 0 || stdout_limit > 64 * 1024 * 1024
      || stderr_limit < 0 || stderr_limit > 64 * 1024 * 1024) {
    return ono_v_err(ono_system_error_value("InvalidInput", "process.runBounded", cmd,
                                           EINVAL,
                                           "output limits must be between 0 and 67108864"));
  }
  int64_t argument_count = ono_list_len(args);
  if (argument_count < 0 || argument_count > 65535) {
    return ono_system_limit_result("process.runBounded", cmd, "too many process arguments");
  }
  char **argv = calloc((size_t)argument_count + 2, sizeof(char *));
  if (!argv) return ono_system_limit_result("process.runBounded", cmd, "out of memory preparing arguments");
  argv[0] = (char *)ono_as_cstr(cmd);
  for (int64_t i = 0; i < argument_count; i++) {
    OnoVal argument = ono_list_get(args, i);
    if (argument.tag != ONO_TAG_STR || ono_string_has_nul(argument)) {
      free(argv);
      return ono_v_err(ono_system_error_value("InvalidInput", "process.runBounded", cmd,
                                             EINVAL, "process argument contains NUL"));
    }
    argv[i + 1] = (char *)ono_as_cstr(argument);
  }
  argv[argument_count + 1] = NULL;

  FILE *input_file = tmpfile();
  FILE *output_file = tmpfile();
  FILE *error_file = tmpfile();
  if (!input_file || !output_file || !error_file) {
    int error_code = errno;
    if (input_file) fclose(input_file);
    if (output_file) fclose(output_file);
    if (error_file) fclose(error_file);
    free(argv);
    return ono_system_errno_result("process.runBounded", cmd, error_code);
  }
  const char *input_bytes = ono_as_cstr(input);
  size_t input_length = (size_t)ono_string_len(input);
  if (fwrite(input_bytes, 1, input_length, input_file) != input_length
      || fflush(input_file) != 0 || fseek(input_file, 0, SEEK_SET) != 0) {
    int error_code = errno;
    fclose(input_file); fclose(output_file); fclose(error_file); free(argv);
    return ono_system_errno_result("process.runBounded", cmd, error_code);
  }

  pid_t pid = fork();
  if (pid < 0) {
    int error_code = errno;
    fclose(input_file); fclose(output_file); fclose(error_file); free(argv);
    return ono_system_errno_result("process.runBounded", cmd, error_code);
  }
  if (pid == 0) {
    (void)setpgid(0, 0);
    if (dup2(fileno(input_file), STDIN_FILENO) < 0
        || dup2(fileno(output_file), STDOUT_FILENO) < 0
        || dup2(fileno(error_file), STDERR_FILENO) < 0) _exit(126);
    fclose(input_file); fclose(output_file); fclose(error_file);
    execvp(argv[0], argv);
    _exit(127);
  }
  free(argv);
  fclose(input_file);
  (void)setpgid(pid, pid);

  int status = 0;
  const char *limit = NULL;
  int64_t started = ono_clock_milliseconds(CLOCK_MONOTONIC);
  if (started < 0) {
    int error_code = errno;
    kill(-pid, SIGKILL); kill(pid, SIGKILL); (void)waitpid(pid, &status, 0);
    fclose(output_file); fclose(error_file);
    return ono_system_errno_result("process.runBounded", cmd, error_code);
  }
  for (;;) {
    pid_t waited = waitpid(pid, &status, WNOHANG);
    if (waited == pid) break;
    if (waited < 0 && errno != EINTR) {
      int error_code = errno;
      kill(-pid, SIGKILL); kill(pid, SIGKILL); (void)waitpid(pid, &status, 0);
      fclose(output_file); fclose(error_file);
      return ono_system_errno_result("process.runBounded", cmd, error_code);
    }
    struct stat stdout_status;
    struct stat stderr_status;
    if (fstat(fileno(output_file), &stdout_status) != 0
        || fstat(fileno(error_file), &stderr_status) != 0) {
      int error_code = errno;
      kill(-pid, SIGKILL); kill(pid, SIGKILL); (void)waitpid(pid, &status, 0);
      fclose(output_file); fclose(error_file);
      return ono_system_errno_result("process.runBounded", cmd, error_code);
    }
    if (stdout_status.st_size > stdout_limit) limit = "StdoutLimitExceeded";
    else if (stderr_status.st_size > stderr_limit) limit = "StderrLimitExceeded";
    else {
      int64_t now = ono_clock_milliseconds(CLOCK_MONOTONIC);
      if (now < 0) {
        int error_code = errno;
        kill(-pid, SIGKILL); kill(pid, SIGKILL); (void)waitpid(pid, &status, 0);
        fclose(output_file); fclose(error_file);
        return ono_system_errno_result("process.runBounded", cmd, error_code);
      }
      if (now - started >= timeout) limit = "TimeLimitExceeded";
    }
    if (limit) {
      kill(-pid, SIGKILL);
      kill(pid, SIGKILL);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
      break;
    }
    struct timespec pause = {0, 2 * 1000 * 1000};
    while (nanosleep(&pause, &pause) != 0 && errno == EINTR) {}
  }

  struct stat stdout_status;
  struct stat stderr_status;
  if (fstat(fileno(output_file), &stdout_status) != 0
      || fstat(fileno(error_file), &stderr_status) != 0) {
    int error_code = errno;
    fclose(output_file); fclose(error_file);
    return ono_system_errno_result("process.runBounded", cmd, error_code);
  }
  if (!limit && stdout_status.st_size > stdout_limit) limit = "StdoutLimitExceeded";
  if (!limit && stderr_status.st_size > stderr_limit) limit = "StderrLimitExceeded";
  size_t stdout_length = 0;
  size_t stderr_length = 0;
  char *stdout_buffer = ono_read_file_prefix(output_file, (size_t)stdout_limit, &stdout_length);
  char *stderr_buffer = ono_read_file_prefix(error_file, (size_t)stderr_limit, &stderr_length);
  fclose(output_file); fclose(error_file);
  if (!stdout_buffer || !stderr_buffer) {
    free(stdout_buffer); free(stderr_buffer);
    return ono_v_err(ono_system_error_value("Other", "process.runBounded", cmd,
                                           EIO, "cannot read captured process output"));
  }
  OnoVal stdout_bytes = ono_v_str(stdout_buffer, (int64_t)stdout_length);
  OnoVal stderr_bytes = ono_v_str(stderr_buffer, (int64_t)stderr_length);
  free(stdout_buffer); free(stderr_buffer);
  return ono_v_ok(limit
    ? ono_limited_capture(limit, stdout_bytes, stderr_bytes)
    : ono_completed_capture(status, stdout_bytes, stderr_bytes));
}

/* Canonical finite-process operation. It deliberately reuses the exact spawn
 * request schema and spawn primitive; only the bounded file-backed transport
 * and supervision loop are fused here to avoid pipe deadlocks and arena churn. */
OnoVal ono_posix_process_run_request(OnoVal request) {
  OnoVal input = ono_field(request, "input");
  OnoVal input_bytes = ono_is_tag(input, "RunInput")
    ? ono_field(input, "bytes") : ono_v_str("", 0);
  int64_t input_length = ono_string_len(input_bytes);
  int64_t timeout = ono_as_int(ono_field(ono_field(request, "timeout"), "milliseconds"));
  int64_t stdout_limit = ono_as_int(ono_field(ono_field(request, "stdoutLimit"), "bytes"));
  int64_t stderr_limit = ono_as_int(ono_field(ono_field(request, "stderrLimit"), "bytes"));
  if (input_length < 0 || input_length > 64 * 1024 * 1024) {
    return ono_system_limit_result("process.run", ono_v_unit(),
                                   "stdin must not exceed 67108864 bytes");
  }
  if (timeout <= 0 || timeout > 24 * 60 * 60 * 1000) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", "process.run", ono_v_unit(), EINVAL,
      "timeout must be between 1 and 86400000 milliseconds"));
  }
  if (stdout_limit < 0 || stdout_limit > 64 * 1024 * 1024
      || stderr_limit < 0 || stderr_limit > 64 * 1024 * 1024) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", "process.run", ono_v_unit(), EINVAL,
      "output limits must be between 0 and 67108864 bytes"));
  }

  FILE *input_file = tmpfile();
  FILE *output_file = tmpfile();
  FILE *error_file = tmpfile();
  if (!input_file || !output_file || !error_file) {
    int error_code = errno;
    if (input_file) fclose(input_file);
    if (output_file) fclose(output_file);
    if (error_file) fclose(error_file);
    return ono_system_errno_result("process.run.storage", ono_v_unit(), error_code);
  }
  if (fwrite(ono_as_cstr(input_bytes), 1, (size_t)input_length, input_file)
        != (size_t)input_length
      || fflush(input_file) != 0 || fseek(input_file, 0, SEEK_SET) != 0) {
    int error_code = errno;
    fclose(input_file); fclose(output_file); fclose(error_file);
    return ono_system_errno_result("process.run.input", ono_v_unit(), error_code);
  }

  int child_input = dup(fileno(input_file));
  int child_output = dup(fileno(output_file));
  int child_error = dup(fileno(error_file));
  if (child_input < 0 || child_output < 0 || child_error < 0) {
    int error_code = errno;
    if (child_input >= 0) close(child_input);
    if (child_output >= 0) close(child_output);
    if (child_error >= 0) close(child_error);
    fclose(input_file); fclose(output_file); fclose(error_file);
    return ono_system_errno_result("process.run.streams", ono_v_unit(), error_code);
  }
  ono_stream_set_cloexec(child_input);
  ono_stream_set_cloexec(child_output);
  ono_stream_set_cloexec(child_error);

  const char *read_from_keys[1] = {"stream"};
  OnoVal read_from_vals[1] = {ono_stream_handle("StreamReading", child_input)};
  OnoVal stdin_source = ono_v_rec("ReadFrom", read_from_keys, read_from_vals, 1);
  const char *write_to_keys[1] = {"stream"};
  OnoVal stdout_vals[1] = {ono_stream_handle("StreamWriting", child_output)};
  OnoVal stderr_vals[1] = {ono_stream_handle("StreamWriting", child_error)};
  OnoVal stdout_sink = ono_v_rec("WriteTo", write_to_keys, stdout_vals, 1);
  OnoVal stderr_sink = ono_v_rec("WriteTo", write_to_keys, stderr_vals, 1);
  const char *stdio_keys[3] = {"stdin", "stdout", "stderr"};
  OnoVal stdio_vals[3] = {stdin_source, stdout_sink, stderr_sink};
  OnoVal standard_io = ono_v_rec("StandardIo", stdio_keys, stdio_vals, 3);
  const char *spawn_keys[5] = {
    "command", "environment", "workingDirectory", "standardIo", "family",
  };
  OnoVal spawn_vals[5] = {
    ono_field(request, "command"),
    ono_field(request, "environment"),
    ono_field(request, "workingDirectory"),
    standard_io,
    ono_v_adt0("NewProcessGroup"),
  };
  OnoVal spawn_request = ono_v_rec("SpawnRequest", spawn_keys, spawn_vals, 5);
  OnoVal spawned_result = ono_posix_process_spawn(spawn_request);
  if (!ono_is_tag(spawned_result, "Ok")) {
    fclose(input_file); fclose(output_file); fclose(error_file);
    return spawned_result;
  }
  OnoVal spawned = ono_tag_arg(spawned_result, 0);
  pid_t pid = ono_process_pid(ono_field(spawned, "process"));
  fclose(input_file);

  int status = 0;
  const char *limit = NULL;
  int64_t started = ono_clock_milliseconds(CLOCK_MONOTONIC);
  if (started < 0) {
    int error_code = errno;
    kill(-pid, SIGKILL); kill(pid, SIGKILL);
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    fclose(output_file); fclose(error_file);
    return ono_system_errno_result("process.run.clock", ono_v_unit(), error_code);
  }
  for (;;) {
    pid_t waited = waitpid(pid, &status, WNOHANG);
    if (waited == pid) break;
    if (waited < 0 && errno != EINTR) {
      int error_code = errno;
      kill(-pid, SIGKILL); kill(pid, SIGKILL);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
      fclose(output_file); fclose(error_file);
      return ono_system_errno_result("process.run.wait", ono_v_unit(), error_code);
    }
    struct stat stdout_status;
    struct stat stderr_status;
    if (fstat(fileno(output_file), &stdout_status) != 0
        || fstat(fileno(error_file), &stderr_status) != 0) {
      int error_code = errno;
      kill(-pid, SIGKILL); kill(pid, SIGKILL);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
      fclose(output_file); fclose(error_file);
      return ono_system_errno_result("process.run.capture", ono_v_unit(), error_code);
    }
    if (stdout_status.st_size > stdout_limit) limit = "StdoutLimitExceeded";
    else if (stderr_status.st_size > stderr_limit) limit = "StderrLimitExceeded";
    else {
      int64_t now = ono_clock_milliseconds(CLOCK_MONOTONIC);
      if (now < 0) {
        int error_code = errno;
        kill(-pid, SIGKILL); kill(pid, SIGKILL);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        fclose(output_file); fclose(error_file);
        return ono_system_errno_result("process.run.clock", ono_v_unit(), error_code);
      }
      if (now - started >= timeout) limit = "TimeLimitExceeded";
    }
    if (limit) {
      kill(-pid, SIGKILL); kill(pid, SIGKILL);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
      break;
    }
    struct timespec pause = {0, 2 * 1000 * 1000};
    while (nanosleep(&pause, &pause) != 0 && errno == EINTR) {}
  }

  struct stat final_stdout;
  struct stat final_stderr;
  if (fstat(fileno(output_file), &final_stdout) != 0
      || fstat(fileno(error_file), &final_stderr) != 0) {
    int error_code = errno;
    fclose(output_file); fclose(error_file);
    return ono_system_errno_result("process.run.capture", ono_v_unit(), error_code);
  }
  if (!limit && final_stdout.st_size > stdout_limit) limit = "StdoutLimitExceeded";
  if (!limit && final_stderr.st_size > stderr_limit) limit = "StderrLimitExceeded";
  size_t stdout_length = 0;
  size_t stderr_length = 0;
  char *stdout_buffer = ono_read_file_prefix(output_file, (size_t)stdout_limit,
                                             &stdout_length);
  char *stderr_buffer = ono_read_file_prefix(error_file, (size_t)stderr_limit,
                                             &stderr_length);
  fclose(output_file); fclose(error_file);
  if (!stdout_buffer || !stderr_buffer) {
    free(stdout_buffer); free(stderr_buffer);
    return ono_v_err(ono_system_error_value(
      "Other", "process.run.capture", ono_v_unit(), EIO,
      "cannot read captured process output"));
  }
  OnoVal stdout_bytes = ono_v_str(stdout_buffer, (int64_t)stdout_length);
  OnoVal stderr_bytes = ono_v_str(stderr_buffer, (int64_t)stderr_length);
  free(stdout_buffer); free(stderr_buffer);
  return ono_v_ok(limit
    ? ono_limited_capture(limit, stdout_bytes, stderr_bytes)
    : ono_completed_capture(status, stdout_bytes, stderr_bytes));
}

OnoVal ono_posix_clock_unix_milliseconds(OnoVal unused) {
  (void)unused;
  int64_t value = ono_clock_milliseconds(CLOCK_REALTIME);
  return value < 0
    ? ono_system_errno_result("clock.unixMilliseconds", ono_v_unit(), errno)
    : ono_v_ok(ono_v_int(value));
}

OnoVal ono_posix_clock_monotonic_milliseconds(OnoVal unused) {
  (void)unused;
  int64_t value = ono_clock_milliseconds(CLOCK_MONOTONIC);
  return value < 0
    ? ono_system_errno_result("clock.monotonicMilliseconds", ono_v_unit(), errno)
    : ono_v_ok(ono_v_int(value));
}

OnoVal ono_posix_clock_sleep_milliseconds(OnoVal milliseconds) {
  int64_t value = ono_as_int(milliseconds);
  if (value < 0 || value > 24 * 60 * 60 * 1000) {
    return ono_v_err(ono_system_error_value("InvalidInput", "clock.sleepMilliseconds",
                                           ono_v_unit(), EINVAL,
                                           "milliseconds must be between 0 and 86400000"));
  }
  struct timespec remaining = {value / 1000, (value % 1000) * 1000000};
  while (nanosleep(&remaining, &remaining) != 0) {
    if (errno == EINTR) continue;
    return ono_system_errno_result("clock.sleepMilliseconds", ono_v_unit(), errno);
  }
  return ono_v_ok(ono_v_adt0("Slept"));
}

OnoVal ono_posix_random_bytes(OnoVal count) {
  int64_t requested = ono_as_int(count);
  if (requested < 0 || requested > 64 * 1024 * 1024) {
    return ono_v_err(ono_system_error_value("InvalidInput", "random.bytes", ono_v_unit(),
                                           EINVAL, "count must be between 0 and 67108864"));
  }
  size_t length = (size_t)requested;
  char *buffer = malloc(length == 0 ? 1 : length);
  if (!buffer) return ono_system_limit_result("random.bytes", ono_v_unit(), "out of memory");
  int descriptor = open("/dev/urandom", O_RDONLY);
  if (descriptor < 0) {
    int error_code = errno; free(buffer);
    return ono_system_errno_result("random.bytes", ono_v_unit(), error_code);
  }
  size_t offset = 0;
  while (offset < length) {
    ssize_t read_count = read(descriptor, buffer + offset, length - offset);
    if (read_count < 0 && errno == EINTR) continue;
    if (read_count <= 0) {
      int error_code = read_count < 0 ? errno : EIO;
      close(descriptor); free(buffer);
      return ono_system_errno_result("random.bytes", ono_v_unit(), error_code);
    }
    offset += (size_t)read_count;
  }
  close(descriptor);
  OnoVal result = ono_v_str(buffer, (int64_t)length);
  free(buffer);
  return ono_v_ok(result);
}

/* ── Bytes (payload = OnoStr reuse / raw buffer via ONO_TAG_STR-like box) ── */
/* Represent bytes as STR for simplicity (utf8 payload). */

OnoVal ono_bytes_empty(void) { return ono_v_str("", 0); }

OnoVal ono_bytes_from_utf8(OnoVal s) {
  if (s.tag != ONO_TAG_STR) return ono_bytes_empty();
  return s;
}

OnoVal ono_bytes_to_utf8(OnoVal b) {
  if (b.tag != ONO_TAG_STR) return ono_v_none();
  return ono_valid_utf8((const unsigned char *)ono_as_cstr(b),
                        (size_t)ono_string_len(b)) ? ono_v_some(b) : ono_v_none();
}

OnoVal ono_bytes_length(OnoVal b) {
  return ono_v_int(ono_string_len(b));
}

OnoVal ono_bytes_concat(OnoVal a, OnoVal b) {
  return ono_string_concat(a, b);
}

OnoVal ono_bytes_slice(OnoVal bytes, OnoVal from, OnoVal to) {
  int64_t length = ono_string_len(bytes);
  int64_t start = ono_as_int(from);
  int64_t end = ono_as_int(to);
  if (start < 0) start = 0;
  if (end < 0) end = 0;
  if (start > length) start = length;
  if (end > length) end = length;
  if (end < start) end = start;
  return ono_v_str(ono_as_cstr(bytes) + start, end - start);
}

OnoVal ono_bytes_get(OnoVal bytes, OnoVal at) {
  int64_t index = ono_as_int(at);
  int64_t length = ono_string_len(bytes);
  if (index < 0 || index >= length) return ono_v_none();
  const unsigned char *data = (const unsigned char *)ono_as_cstr(bytes);
  return ono_v_some(ono_v_int(data[index]));
}

OnoVal ono_bytes_from_int_list(OnoVal values) {
  int64_t length = ono_list_len(values);
  if (length <= 0) return ono_bytes_empty();
  unsigned char *data = malloc((size_t)length);
  if (!data) abort();
  for (int64_t i = 0; i < length; i++) data[i] = (unsigned char)ono_as_int(ono_list_get(values, i));
  OnoVal result = ono_v_str((const char *)data, length);
  free(data);
  return result;
}

OnoVal ono_bytes_to_int_list(OnoVal bytes) {
  int64_t length = ono_string_len(bytes);
  if (length <= 0) return ono_v_list(NULL, 0);
  const unsigned char *data = (const unsigned char *)ono_as_cstr(bytes);
  OnoVal *items = malloc(sizeof(OnoVal) * (size_t)length);
  if (!items) abort();
  for (int64_t i = 0; i < length; i++) items[i] = ono_v_int(data[i]);
  OnoVal result = ono_v_list(items, length);
  free(items);
  return result;
}

OnoVal ono_bytes_u8(OnoVal value) {
  unsigned char byte = (unsigned char)ono_as_int(value);
  return ono_v_str((const char *)&byte, 1);
}

OnoVal ono_bytes_i32_be(OnoVal value) {
  uint32_t number = (uint32_t)ono_as_int(value);
  unsigned char bytes[4] = {
    (unsigned char)(number >> 24), (unsigned char)(number >> 16),
    (unsigned char)(number >> 8), (unsigned char)number,
  };
  return ono_v_str((const char *)bytes, 4);
}

OnoVal ono_bytes_i16_be(OnoVal value) {
  uint16_t number = (uint16_t)ono_as_int(value);
  unsigned char bytes[2] = {(unsigned char)(number >> 8), (unsigned char)number};
  return ono_v_str((const char *)bytes, 2);
}

static OnoVal ono_bytes_out_of_range(void) {
  return ono_v_err(ono_v_adt0("OutOfRange"));
}

OnoVal ono_bytes_read_i32_be(OnoVal bytes, OnoVal at) {
  int64_t index = ono_as_int(at);
  int64_t length = ono_string_len(bytes);
  if (index < 0 || index > length - 4) return ono_bytes_out_of_range();
  const unsigned char *data = (const unsigned char *)ono_as_cstr(bytes) + index;
  uint32_t value = ((uint32_t)data[0] << 24) | ((uint32_t)data[1] << 16)
    | ((uint32_t)data[2] << 8) | (uint32_t)data[3];
  return ono_v_ok(ono_v_int((int64_t)value));
}

OnoVal ono_bytes_read_i16_be(OnoVal bytes, OnoVal at) {
  int64_t index = ono_as_int(at);
  int64_t length = ono_string_len(bytes);
  if (index < 0 || index > length - 2) return ono_bytes_out_of_range();
  const unsigned char *data = (const unsigned char *)ono_as_cstr(bytes) + index;
  return ono_v_ok(ono_v_int(((int64_t)data[0] << 8) | data[1]));
}

OnoVal ono_bytes_read_u8(OnoVal bytes, OnoVal at) {
  int64_t index = ono_as_int(at);
  int64_t length = ono_string_len(bytes);
  if (index < 0 || index >= length) return ono_bytes_out_of_range();
  const unsigned char *data = (const unsigned char *)ono_as_cstr(bytes);
  return ono_v_ok(ono_v_int(data[index]));
}

/* ── Dict: list of Entry records {key, value} under ADT name Dict ── */
static OnoVal dict_entries(OnoVal d) {
  if (d.tag != ONO_TAG_REC && d.tag != ONO_TAG_ADT) return ono_v_list(NULL, 0);
  return ono_field(d, "entries");
}

OnoVal ono_dict_empty(void) {
  const char *keys[1] = {"entries"};
  OnoVal vals[1] = {ono_v_list(NULL, 0)};
  return ono_v_rec("Dict", keys, vals, 1);
}

/* Build Dict from a list of Entry(key,value) records. Later entries win. */
OnoVal ono_dict_from(OnoVal entries) {
  OnoVal d = ono_dict_empty();
  int64_t n = ono_list_len(entries);
  for (int64_t i = 0; i < n; i++) {
    OnoVal e = ono_list_get(entries, i);
    d = ono_dict_insert(d, ono_field(e, "key"), ono_field(e, "value"));
  }
  return d;
}

OnoVal ono_dict_insert(OnoVal d, OnoVal key, OnoVal val) {
  OnoVal ents = dict_entries(d);
  /* Prepend Entry(key,value) record */
  const char *ek[2] = {"key", "value"};
  OnoVal ev[2] = {key, val};
  OnoVal entry = ono_v_rec("Entry", ek, ev, 2);
  OnoVal next = ono_list_prepend(entry, ents);
  const char *keys[1] = {"entries"};
  OnoVal vals[1] = {next};
  return ono_v_rec("Dict", keys, vals, 1);
}

OnoVal ono_dict_get(OnoVal d, OnoVal key) {
  OnoVal ents = dict_entries(d);
  int64_t n = ono_list_len(ents);
  for (int64_t i = 0; i < n; i++) {
    OnoVal e = ono_list_get(ents, i);
    OnoVal k = ono_field(e, "key");
    if (ono_as_bool(ono_rt_eq(k, key))) return ono_v_some(ono_field(e, "value"));
  }
  return ono_v_none();
}

OnoVal ono_dict_to_list(OnoVal d) { return dict_entries(d); }

/* ── JSON ────────────────────────────────────────────────────────────── */
/* JsonValue is opaque in Ono and uses the runtime's ordinary closed values,
 * matching the Rust implementation: strings/ints/bools/floats directly,
 * unit for null, lists for arrays, and records for objects. */

#define ONO_JSON_MAX_INPUT (64u * 1024u * 1024u)
#define ONO_JSON_MAX_DEPTH 256

typedef struct {
  const char *source;
  size_t length;
  size_t at;
  int depth;
  const char *error;
} OnoJsonParser;

typedef struct {
  char *data;
  size_t length;
  size_t capacity;
  bool failed;
} OnoJsonBuffer;

static OnoVal ono_json_decode_error(const char *message) {
  const char *keys[2] = {"path", "message"};
  const char *text = message ? message : "invalid json";
  OnoVal vals[2] = {ono_v_str("", 0), ono_v_str(text, (int64_t)strlen(text))};
  return ono_v_rec("DecodeError", keys, vals, 2);
}

static void ono_json_skip(OnoJsonParser *parser) {
  while (parser->at < parser->length) {
    char c = parser->source[parser->at];
    if (c != ' ' && c != '\n' && c != '\r' && c != '\t') break;
    parser->at++;
  }
}

static bool ono_json_take(OnoJsonParser *parser, char expected) {
  ono_json_skip(parser);
  if (parser->at < parser->length && parser->source[parser->at] == expected) {
    parser->at++;
    return true;
  }
  return false;
}

static bool ono_json_hex(char c) {
  return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
         (c >= 'A' && c <= 'F');
}

static uint32_t ono_json_hex_value(char c) {
  if (c >= '0' && c <= '9') return (uint32_t)(c - '0');
  if (c >= 'a' && c <= 'f') return (uint32_t)(c - 'a' + 10);
  return (uint32_t)(c - 'A' + 10);
}

static bool ono_json_parse_hex4(OnoJsonParser *parser, uint32_t *value) {
  if (parser->length - parser->at < 4) return false;
  uint32_t scalar = 0;
  for (size_t i = 0; i < 4; i++) {
    char c = parser->source[parser->at + i];
    if (!ono_json_hex(c)) return false;
    scalar = (scalar << 4) | ono_json_hex_value(c);
  }
  parser->at += 4;
  *value = scalar;
  return true;
}

static size_t ono_json_append_utf8(char *decoded, size_t used, uint32_t scalar) {
  if (scalar <= 0x7f) {
    decoded[used++] = (char)scalar;
  } else if (scalar <= 0x7ff) {
    decoded[used++] = (char)(0xc0 | (scalar >> 6));
    decoded[used++] = (char)(0x80 | (scalar & 0x3f));
  } else if (scalar <= 0xffff) {
    decoded[used++] = (char)(0xe0 | (scalar >> 12));
    decoded[used++] = (char)(0x80 | ((scalar >> 6) & 0x3f));
    decoded[used++] = (char)(0x80 | (scalar & 0x3f));
  } else {
    decoded[used++] = (char)(0xf0 | (scalar >> 18));
    decoded[used++] = (char)(0x80 | ((scalar >> 12) & 0x3f));
    decoded[used++] = (char)(0x80 | ((scalar >> 6) & 0x3f));
    decoded[used++] = (char)(0x80 | (scalar & 0x3f));
  }
  return used;
}

static bool ono_json_parse_string(OnoJsonParser *parser, OnoVal *out) {
  ono_json_skip(parser);
  if (parser->at >= parser->length || parser->source[parser->at] != '"') {
    parser->error = "expected string";
    return false;
  }
  parser->at++;
  size_t remaining = parser->length - parser->at;
  char *decoded = malloc(remaining + 1);
  if (!decoded) ono_panic("json parser workspace allocation failed");
  size_t used = 0;
  while (parser->at < parser->length) {
    unsigned char c = (unsigned char)parser->source[parser->at++];
    if (c == '"') {
      *out = ono_v_str(decoded, (int64_t)used);
      free(decoded);
      return true;
    }
    if (c < 0x20) {
      parser->error = "unescaped control character in string";
      free(decoded);
      return false;
    }
    if (c != '\\') {
      decoded[used++] = (char)c;
      continue;
    }
    if (parser->at >= parser->length) {
      parser->error = "unterminated string escape";
      free(decoded);
      return false;
    }
    char escaped = parser->source[parser->at++];
    if (escaped == '"' || escaped == '\\' || escaped == '/') decoded[used++] = escaped;
    else if (escaped == 'b') decoded[used++] = '\b';
    else if (escaped == 'f') decoded[used++] = '\f';
    else if (escaped == 'n') decoded[used++] = '\n';
    else if (escaped == 'r') decoded[used++] = '\r';
    else if (escaped == 't') decoded[used++] = '\t';
    else if (escaped == 'u') {
      uint32_t scalar;
      if (!ono_json_parse_hex4(parser, &scalar)) {
        parser->error = "invalid unicode escape";
        free(decoded);
        return false;
      }
      if (scalar >= 0xd800 && scalar <= 0xdbff) {
        if (parser->length - parser->at < 6 ||
            parser->source[parser->at] != '\\' ||
            parser->source[parser->at + 1] != 'u') {
          parser->error = "missing low surrogate after unicode escape";
          free(decoded);
          return false;
        }
        parser->at += 2;
        uint32_t low;
        if (!ono_json_parse_hex4(parser, &low) || low < 0xdc00 || low > 0xdfff) {
          parser->error = "invalid low surrogate in unicode escape";
          free(decoded);
          return false;
        }
        scalar = 0x10000 + ((scalar - 0xd800) << 10) + (low - 0xdc00);
      } else if (scalar >= 0xdc00 && scalar <= 0xdfff) {
        parser->error = "unexpected low surrogate in unicode escape";
        free(decoded);
        return false;
      }
      used = ono_json_append_utf8(decoded, used, scalar);
    } else {
      parser->error = "invalid string escape";
      free(decoded);
      return false;
    }
  }
  parser->error = "unterminated string";
  free(decoded);
  return false;
}

static bool ono_json_parse_value(OnoJsonParser *parser, OnoVal *out);

static bool ono_json_grow(void **items, size_t item_size, size_t *capacity,
                          size_t needed) {
  if (needed <= *capacity) return true;
  size_t next = *capacity ? *capacity * 2 : 8;
  if (next < needed) next = needed;
  if (next > SIZE_MAX / item_size || next * item_size > ONO_JSON_MAX_INPUT) return false;
  void *grown = realloc(*items, next * item_size);
  if (!grown) return false;
  *items = grown;
  *capacity = next;
  return true;
}

static bool ono_json_parse_array(OnoJsonParser *parser, OnoVal *out) {
  parser->at++;
  OnoVal *items = NULL;
  size_t count = 0, capacity = 0;
  if (ono_json_take(parser, ']')) {
    *out = ono_v_list(NULL, 0);
    return true;
  }
  for (;;) {
    if (!ono_json_grow((void **)&items, sizeof(OnoVal), &capacity, count + 1)) {
      parser->error = "json array is too large";
      free(items);
      return false;
    }
    if (!ono_json_parse_value(parser, &items[count])) {
      free(items);
      return false;
    }
    count++;
    if (ono_json_take(parser, ']')) break;
    if (!ono_json_take(parser, ',')) {
      parser->error = "expected ',' or ']'";
      free(items);
      return false;
    }
  }
  *out = ono_v_list(items, (int64_t)count);
  free(items);
  return true;
}

static bool ono_json_parse_object(OnoJsonParser *parser, OnoVal *out) {
  parser->at++;
  const char **keys = NULL;
  OnoVal *values = NULL;
  size_t count = 0, key_capacity = 0, value_capacity = 0;
  if (ono_json_take(parser, '}')) {
    *out = ono_v_rec("", NULL, NULL, 0);
    return true;
  }
  for (;;) {
    OnoVal key;
    if (!ono_json_parse_string(parser, &key)) goto fail;
    if (!ono_json_take(parser, ':')) {
      parser->error = "expected ':'";
      goto fail;
    }
    if (!ono_json_grow((void **)&keys, sizeof(char *), &key_capacity, count + 1) ||
        !ono_json_grow((void **)&values, sizeof(OnoVal), &value_capacity, count + 1)) {
      parser->error = "json object is too large";
      goto fail;
    }
    keys[count] = ono_as_cstr(key);
    if (!ono_json_parse_value(parser, &values[count])) goto fail;
    count++;
    if (ono_json_take(parser, '}')) break;
    if (!ono_json_take(parser, ',')) {
      parser->error = "expected ',' or '}'";
      goto fail;
    }
  }
  *out = ono_v_rec("", keys, values, (int64_t)count);
  free(keys);
  free(values);
  return true;
fail:
  free(keys);
  free(values);
  return false;
}

static bool ono_json_parse_number(OnoJsonParser *parser, OnoVal *out) {
  size_t start = parser->at;
  if (parser->source[parser->at] == '-') parser->at++;
  if (parser->at >= parser->length) goto bad;
  if (parser->source[parser->at] == '0') {
    parser->at++;
    if (parser->at < parser->length && parser->source[parser->at] >= '0' &&
        parser->source[parser->at] <= '9') goto bad;
  } else if (parser->source[parser->at] >= '1' && parser->source[parser->at] <= '9') {
    while (parser->at < parser->length && parser->source[parser->at] >= '0' &&
           parser->source[parser->at] <= '9') parser->at++;
  } else goto bad;
  bool is_float = false;
  if (parser->at < parser->length && parser->source[parser->at] == '.') {
    is_float = true;
    parser->at++;
    size_t digits = parser->at;
    while (parser->at < parser->length && parser->source[parser->at] >= '0' &&
           parser->source[parser->at] <= '9') parser->at++;
    if (digits == parser->at) goto bad;
  }
  if (parser->at < parser->length &&
      (parser->source[parser->at] == 'e' || parser->source[parser->at] == 'E')) {
    is_float = true;
    parser->at++;
    if (parser->at < parser->length &&
        (parser->source[parser->at] == '+' || parser->source[parser->at] == '-')) parser->at++;
    size_t digits = parser->at;
    while (parser->at < parser->length && parser->source[parser->at] >= '0' &&
           parser->source[parser->at] <= '9') parser->at++;
    if (digits == parser->at) goto bad;
  }
  size_t length = parser->at - start;
  char *number = malloc(length + 1);
  if (!number) ono_panic("json number workspace allocation failed");
  memcpy(number, parser->source + start, length);
  number[length] = '\0';
  if (is_float) {
    char *end = NULL;
    double value = strtod(number, &end);
    if (!end || *end != '\0' || !isfinite(value)) {
      free(number);
      goto bad;
    }
    *out = ono_v_float(value);
  } else {
    char *end = NULL;
    long long value = strtoll(number, &end, 10);
    if (!end || *end != '\0') {
      free(number);
      goto bad;
    }
    *out = ono_v_int((int64_t)value);
  }
  free(number);
  return true;
bad:
  parser->error = "invalid json number";
  return false;
}

static bool ono_json_literal(OnoJsonParser *parser, const char *literal,
                             OnoVal value, OnoVal *out) {
  size_t n = strlen(literal);
  if (parser->length - parser->at < n ||
      memcmp(parser->source + parser->at, literal, n) != 0) return false;
  parser->at += n;
  *out = value;
  return true;
}

static bool ono_json_parse_value(OnoJsonParser *parser, OnoVal *out) {
  ono_json_skip(parser);
  if (parser->at >= parser->length) {
    parser->error = "expected json value";
    return false;
  }
  if (parser->depth >= ONO_JSON_MAX_DEPTH) {
    parser->error = "json nesting limit exceeded";
    return false;
  }
  parser->depth++;
  char c = parser->source[parser->at];
  bool ok;
  if (c == '"') ok = ono_json_parse_string(parser, out);
  else if (c == '[') ok = ono_json_parse_array(parser, out);
  else if (c == '{') ok = ono_json_parse_object(parser, out);
  else if (c == '-' || (c >= '0' && c <= '9')) ok = ono_json_parse_number(parser, out);
  else if (c == 't') ok = ono_json_literal(parser, "true", ono_v_bool(true), out);
  else if (c == 'f') ok = ono_json_literal(parser, "false", ono_v_bool(false), out);
  else if (c == 'n') ok = ono_json_literal(parser, "null", ono_v_unit(), out);
  else ok = false;
  if (!ok && !parser->error) parser->error = "invalid json value";
  parser->depth--;
  return ok;
}

static bool ono_json_buffer_reserve(OnoJsonBuffer *buffer, size_t extra) {
  if (buffer->failed || extra > ONO_JSON_MAX_INPUT - buffer->length) {
    buffer->failed = true;
    return false;
  }
  size_t needed = buffer->length + extra;
  if (needed <= buffer->capacity) return true;
  size_t next = buffer->capacity ? buffer->capacity * 2 : 256;
  while (next < needed && next <= ONO_JSON_MAX_INPUT / 2) next *= 2;
  if (next < needed) next = needed;
  char *grown = realloc(buffer->data, next);
  if (!grown) {
    buffer->failed = true;
    return false;
  }
  buffer->data = grown;
  buffer->capacity = next;
  return true;
}

static void ono_json_buffer_bytes(OnoJsonBuffer *buffer, const char *text, size_t n) {
  if (!ono_json_buffer_reserve(buffer, n)) return;
  memcpy(buffer->data + buffer->length, text, n);
  buffer->length += n;
}

static void ono_json_buffer_char(OnoJsonBuffer *buffer, char c) {
  ono_json_buffer_bytes(buffer, &c, 1);
}

static bool ono_json_stringify_into(OnoVal value, OnoJsonBuffer *buffer, int depth);

static void ono_json_quote(OnoVal string, OnoJsonBuffer *buffer) {
  const char *text = ono_as_cstr(string);
  int64_t length = ono_string_len(string);
  ono_json_buffer_char(buffer, '"');
  for (int64_t i = 0; i < length; i++) {
    unsigned char c = (unsigned char)text[i];
    if (c == '"') ono_json_buffer_bytes(buffer, "\\\"", 2);
    else if (c == '\\') ono_json_buffer_bytes(buffer, "\\\\", 2);
    else if (c == '\n') ono_json_buffer_bytes(buffer, "\\n", 2);
    else if (c == '\r') ono_json_buffer_bytes(buffer, "\\r", 2);
    else if (c == '\t') ono_json_buffer_bytes(buffer, "\\t", 2);
    else if (c < 0x20) {
      char escaped[7];
      snprintf(escaped, sizeof escaped, "\\u%04x", c);
      ono_json_buffer_bytes(buffer, escaped, 6);
    } else ono_json_buffer_char(buffer, (char)c);
  }
  ono_json_buffer_char(buffer, '"');
}

static bool ono_json_stringify_into(OnoVal value, OnoJsonBuffer *buffer, int depth) {
  if (depth >= ONO_JSON_MAX_DEPTH) return false;
  if (value.tag == ONO_TAG_UNIT || value.tag == ONO_TAG_NONE) {
    ono_json_buffer_bytes(buffer, "null", 4);
  } else if (value.tag == ONO_TAG_BOOL) {
    if (ono_as_bool(value)) ono_json_buffer_bytes(buffer, "true", 4);
    else ono_json_buffer_bytes(buffer, "false", 5);
  } else if (value.tag == ONO_TAG_INT) {
    char number[32];
    int written = snprintf(number, sizeof number, "%lld", (long long)ono_as_int(value));
    ono_json_buffer_bytes(buffer, number, (size_t)written);
  } else if (value.tag == ONO_TAG_FLOAT) {
    char number[64];
    double f = ono_as_float(value);
    if (!isfinite(f)) return false;
    int written = snprintf(number, sizeof number, "%.17g", f);
    ono_json_buffer_bytes(buffer, number, (size_t)written);
  } else if (value.tag == ONO_TAG_STR) {
    ono_json_quote(value, buffer);
  } else if (ono_val_is_list(value)) {
    ono_json_buffer_char(buffer, '[');
    int64_t n = ono_list_len(value);
    for (int64_t i = 0; i < n; i++) {
      if (i != 0) ono_json_buffer_char(buffer, ',');
      if (!ono_json_stringify_into(ono_list_get(value, i), buffer, depth + 1)) return false;
    }
    ono_json_buffer_char(buffer, ']');
  } else if (value.tag == ONO_TAG_REC || value.tag == ONO_TAG_ADT) {
    OnoRec *record = (OnoRec *)(uintptr_t)value.payload;
    /* Compatibility with values produced by the earlier C runtime. */
    if (record && record->schema->name &&
        strcmp(record->schema->name, "JsonString") == 0)
      return ono_json_stringify_into(ono_field(value, "value"), buffer, depth);
    if (record && record->schema->name &&
        strcmp(record->schema->name, "JsonInt") == 0)
      return ono_json_stringify_into(ono_field(value, "value"), buffer, depth);
    OnoVal entries = ono_field(value, "entries");
    bool is_dict = ono_val_is_list(entries);
    ono_json_buffer_char(buffer, '{');
    int64_t n = is_dict ? ono_list_len(entries)
        : (record ? record->schema->n : 0);
    for (int64_t i = 0; i < n; i++) {
      if (i != 0) ono_json_buffer_char(buffer, ',');
      OnoVal field_value;
      if (is_dict) {
        OnoVal entry = ono_list_get(entries, i);
        OnoVal key = ono_field(entry, "key");
        if (key.tag != ONO_TAG_STR) return false;
        ono_json_quote(key, buffer);
        field_value = ono_field(entry, "value");
      } else {
        const char *field_key = record->schema->keys[i];
        OnoVal key = ono_v_str(field_key, (int64_t)strlen(field_key));
        ono_json_quote(key, buffer);
        field_value = record->vals[i];
      }
      ono_json_buffer_char(buffer, ':');
      if (!ono_json_stringify_into(field_value, buffer, depth + 1)) return false;
    }
    ono_json_buffer_char(buffer, '}');
  } else {
    return false;
  }
  return !buffer->failed;
}

OnoVal ono_json_string(OnoVal s) {
  if (s.tag != ONO_TAG_STR) ono_panic("json.string: expected String");
  return s;
}
OnoVal ono_json_int(OnoVal n) {
  if (n.tag != ONO_TAG_INT) ono_panic("json.int: expected Int");
  return n;
}
OnoVal ono_json_bool(OnoVal b) {
  if (b.tag != ONO_TAG_BOOL) ono_panic("json.bool: expected Bool");
  return b;
}
OnoVal ono_json_null(OnoVal unused) {
  (void)unused;
  return ono_v_unit();
}
OnoVal ono_json_array(OnoVal items) {
  if (!ono_val_is_list(items)) ono_panic("json.array: expected List");
  return items;
}
OnoVal ono_json_object(OnoVal entries) {
  OnoVal list = dict_entries(entries);
  int64_t n = ono_list_len(list);
  const char **keys = NULL;
  OnoVal *values = NULL;
  if (n > 0) {
    if ((uint64_t)n > SIZE_MAX / sizeof(char *) ||
        (uint64_t)n > SIZE_MAX / sizeof(OnoVal)) ono_panic("json.object is too large");
    keys = malloc((size_t)n * sizeof(char *));
    values = malloc((size_t)n * sizeof(OnoVal));
    if (!keys || !values) ono_panic("json.object workspace allocation failed");
  }
  for (int64_t i = 0; i < n; i++) {
    OnoVal entry = ono_list_get(list, i);
    OnoVal key = ono_field(entry, "key");
    if (key.tag != ONO_TAG_STR) ono_panic("json.object: expected String keys");
    keys[i] = ono_as_cstr(key);
    values[i] = ono_field(entry, "value");
  }
  OnoVal result = ono_v_rec("", keys, values, n);
  free(keys);
  free(values);
  return result;
}

OnoVal ono_json_get(OnoVal object, OnoVal key) {
  if ((object.tag != ONO_TAG_REC && object.tag != ONO_TAG_ADT) ||
      key.tag != ONO_TAG_STR) return ono_v_none();
  OnoRec *record = (OnoRec *)(uintptr_t)object.payload;
  if (!record || !record->schema) return ono_v_none();
  const char *wanted = ono_as_cstr(key);
  for (int64_t i = 0; i < record->schema->n; i++) {
    const char *candidate = record->schema->keys[i];
    if (candidate && strcmp(candidate, wanted) == 0) {
      return ono_v_some(record->vals[i]);
    }
  }
  return ono_v_none();
}

OnoVal ono_json_as_string(OnoVal value) {
  return value.tag == ONO_TAG_STR ? ono_v_some(value) : ono_v_none();
}

OnoVal ono_json_as_int(OnoVal value) {
  return value.tag == ONO_TAG_INT ? ono_v_some(value) : ono_v_none();
}

OnoVal ono_json_as_list(OnoVal value) {
  return ono_val_is_list(value) ? ono_v_some(value) : ono_v_none();
}

OnoVal ono_json_stringify(OnoVal value) {
  OnoJsonBuffer buffer = {0};
  if (!ono_json_stringify_into(value, &buffer, 0)) {
    free(buffer.data);
    ono_panic("json.stringify: invalid JsonValue or output limit exceeded");
  }
  OnoVal result = ono_v_str(buffer.data, (int64_t)buffer.length);
  free(buffer.data);
  return result;
}

OnoVal ono_json_parse(OnoVal source) {
  if (source.tag != ONO_TAG_STR) {
    return ono_v_err(ono_json_decode_error("expected String"));
  }
  int64_t signed_length = ono_string_len(source);
  if (signed_length < 0 || (uint64_t)signed_length > ONO_JSON_MAX_INPUT) {
    return ono_v_err(ono_json_decode_error("json input limit exceeded"));
  }
  OnoJsonParser parser = {
    .source = ono_as_cstr(source),
    .length = (size_t)signed_length,
    .at = 0,
    .depth = 0,
    .error = NULL,
  };
  OnoVal value;
  if (!ono_json_parse_value(&parser, &value)) {
    return ono_v_err(ono_json_decode_error(parser.error));
  }
  ono_json_skip(&parser);
  if (parser.at != parser.length) {
    return ono_v_err(ono_json_decode_error("trailing characters after json value"));
  }
  return ono_v_ok(value);
}
