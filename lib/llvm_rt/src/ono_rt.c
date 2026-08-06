#include "ono_rt.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <unistd.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netdb.h>
#include <arpa/inet.h>
#include <stdint.h>
#include <stdatomic.h>
#include <time.h>
#include <dlfcn.h>
#if defined(__APPLE__)
#include <util.h>
#else
#include <pty.h>
#endif
#if defined(__APPLE__) || defined(__linux__)
#include <execinfo.h>
#endif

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
#define ONO_TEXT_BUILDER_MAGIC UINT64_C(0x4f4e4f5442583031)
typedef struct {
  uint64_t magic;
  char *bytes;
  size_t length;
  size_t capacity;
} OnoTextBuilder;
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
struct OnoListCacheEntry;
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
  /* Deep random access is cached only after repeated use and under a global
   * budget. Derived arrays are evictable and never replace the persistent
   * spine, so later compiler phases can reclaim the same cache budget. */
  uint32_t deep_accesses;
  struct OnoListCacheEntry *cache;
} OnoList;
typedef struct OnoListCacheEntry {
  OnoList *owner;
  OnoVal *items;
  size_t bytes;
  struct OnoListCacheEntry *newer;
  struct OnoListCacheEntry *older;
} OnoListCacheEntry;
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
static size_t ono_list_cache_bytes = 0;
static OnoListCacheEntry *ono_list_cache_newest = NULL;
static OnoListCacheEntry *ono_list_cache_oldest = NULL;
static size_t ono_box_nodes = 0;
static size_t ono_record_nodes = 0;
static size_t ono_function_nodes = 0;
static OnoBox *ono_box_cache[1048576];
static OnoStr *ono_string_intern_cache[262144];
static OnoRecSchema *ono_record_schema_cache[65536];
static OnoAdt0Cache *ono_adt0_cache[4096];

static void ono_heap_report_hot_record_schemas(void) {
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

static void ono_list_cache_unlink(OnoListCacheEntry *entry) {
  if (!entry) return;
  if (entry->newer) entry->newer->older = entry->older;
  else ono_list_cache_newest = entry->older;
  if (entry->older) entry->older->newer = entry->newer;
  else ono_list_cache_oldest = entry->newer;
  entry->newer = NULL;
  entry->older = NULL;
}

static void ono_list_cache_touch(OnoListCacheEntry *entry) {
  if (!entry || entry == ono_list_cache_newest) return;
  ono_list_cache_unlink(entry);
  entry->older = ono_list_cache_newest;
  if (ono_list_cache_newest) ono_list_cache_newest->newer = entry;
  else ono_list_cache_oldest = entry;
  ono_list_cache_newest = entry;
}

static void ono_list_cache_evict_oldest(void) {
  OnoListCacheEntry *entry = ono_list_cache_oldest;
  if (!entry) return;
  ono_list_cache_unlink(entry);
  if (entry->owner && entry->owner->cache == entry) entry->owner->cache = NULL;
  if (entry->bytes > ono_list_cache_bytes) abort();
  ono_list_cache_bytes -= entry->bytes;
  free(entry->items);
  free(entry);
}

static void ono_heap_report(void) {
  size_t total_used = ono_heap_used > SIZE_MAX - ono_list_cache_bytes
    ? SIZE_MAX : ono_heap_used + ono_list_cache_bytes;
  fprintf(stderr,
          "ono runtime: heap used=%zu limit=%zu strings=%zu flat-string-bytes=%zu "
          "lists=%zu flat-list-bytes=%zu boxes=%zu records=%zu functions=%zu\n",
          total_used, ono_heap_limit, ono_string_nodes, ono_string_flat_bytes,
          ono_list_nodes, ono_list_flat_bytes, ono_box_nodes, ono_record_nodes,
          ono_function_nodes);
  fprintf(stderr,
          "ono runtime: list nodes: arrays=%zu prepends=%zu appends=%zu slices=%zu "
          "evictable-cache-bytes=%zu\n",
          ono_list_array_nodes, ono_list_prepend_nodes, ono_list_append_nodes,
          ono_list_slice_nodes, ono_list_cache_bytes);
  ono_heap_report_hot_record_schemas();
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
  while (ono_list_cache_oldest &&
         (ono_heap_used > ono_heap_limit ||
          ono_list_cache_bytes > ono_heap_limit - ono_heap_used ||
          bytes > ono_heap_limit - ono_heap_used - ono_list_cache_bytes)) {
    ono_list_cache_evict_oldest();
  }
  size_t total_used = ono_heap_used > SIZE_MAX - ono_list_cache_bytes
    ? SIZE_MAX : ono_heap_used + ono_list_cache_bytes;
  if (total_used > ono_heap_limit || bytes > ono_heap_limit - total_used) {
    fprintf(stderr,
            "ono runtime: heap limit exceeded (used=%zu request=%zu limit=%zu); "
            "possible non-progress loop, or set ONO_MAX_HEAP_BYTES explicitly\n"
            "ono runtime: allocations: strings=%zu flat-string-bytes=%zu "
            "lists=%zu flat-list-bytes=%zu boxes=%zu records=%zu functions=%zu\n",
            total_used, bytes, ono_heap_limit, ono_string_nodes,
            ono_string_flat_bytes, ono_list_nodes, ono_list_flat_bytes,
            ono_box_nodes, ono_record_nodes, ono_function_nodes);
    fprintf(stderr,
            "ono runtime: list nodes: arrays=%zu prepends=%zu appends=%zu slices=%zu "
            "evictable-cache-bytes=%zu\n",
            ono_list_array_nodes, ono_list_prepend_nodes,
            ono_list_append_nodes, ono_list_slice_nodes, ono_list_cache_bytes);
    ono_heap_report_hot_record_schemas();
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

static void ono_list_fill(OnoList *list, int64_t offset, int64_t count,
                          OnoVal *destination) {
  int64_t destination_offset = 0;
  while (count > 0) {
    if (!list || offset < 0 || count > list->len - offset) {
      ono_panic("invalid persistent list range");
    }
    switch (list->kind) {
      case ONO_LIST_ARRAY:
        if (!list->items) ono_panic("list array has no storage");
        memcpy(destination + destination_offset, list->items + offset,
               sizeof(OnoVal) * (size_t)count);
        return;
      case ONO_LIST_PREPEND:
        if (offset == 0) {
          destination[destination_offset++] = list->item;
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

static OnoVal *ono_list_try_cache(OnoList *list) {
  if (!list || list->len <= 0) return NULL;
  if (list->kind == ONO_LIST_ARRAY) return list->items;
  if (list->cache) {
    ono_list_cache_touch(list->cache);
    return list->cache->items;
  }
  ono_heap_configure();
  size_t length = (size_t)list->len;
  if (length > SIZE_MAX / sizeof(OnoVal)) return NULL;
  size_t item_bytes = length * sizeof(OnoVal);
  if (item_bytes > SIZE_MAX - sizeof(OnoListCacheEntry)) return NULL;
  size_t bytes = item_bytes + sizeof(OnoListCacheEntry);
  size_t budget = ono_heap_limit / 8;
  if (budget > 128u * 1024u * 1024u) budget = 128u * 1024u * 1024u;
  if (bytes > budget || ono_heap_used > ono_heap_limit ||
      bytes > ono_heap_limit - ono_heap_used) return NULL;
  while (ono_list_cache_oldest &&
         (ono_list_cache_bytes > budget - bytes ||
          ono_list_cache_bytes > ono_heap_limit - ono_heap_used - bytes)) {
    ono_list_cache_evict_oldest();
  }
  if (ono_list_cache_bytes > budget - bytes ||
      ono_list_cache_bytes > ono_heap_limit - ono_heap_used - bytes) return NULL;
  OnoVal *items = malloc(item_bytes);
  if (!items) return NULL;
  OnoListCacheEntry *entry = malloc(sizeof(OnoListCacheEntry));
  if (!entry) {
    free(items);
    return NULL;
  }
  ono_list_fill(list, 0, list->len, items);
  *entry = (OnoListCacheEntry){
    .owner = list,
    .items = items,
    .bytes = bytes,
    .newer = NULL,
    .older = ono_list_cache_newest,
  };
  if (ono_list_cache_newest) ono_list_cache_newest->newer = entry;
  else ono_list_cache_oldest = entry;
  ono_list_cache_newest = entry;
  list->cache = entry;
  ono_list_cache_bytes += bytes;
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

/* Compiler-private mutable text accumulator. Generated application code never
 * sees this ABI. The self-hosted LLVM emitter otherwise creates one immortal
 * concat node and one twelve-field EmitSt record for every emitted IR line.
 * Capacity growth is charged to the ordinary bounded arena even though the
 * backing allocation uses realloc, so ONO_MAX_HEAP_BYTES remains authoritative.
 */
static OnoTextBuilder *ono_compiler_text_builder(OnoVal value) {
  OnoTextBuilder *builder = (OnoTextBuilder *)(uintptr_t)ono_as_int(value);
  if (!builder || builder->magic != ONO_TEXT_BUILDER_MAGIC) {
    ono_panic("invalid compiler text builder");
  }
  return builder;
}

static void ono_compiler_text_builder_reserve(OnoTextBuilder *builder,
                                               size_t needed) {
  if (needed <= builder->capacity) return;
  size_t capacity = builder->capacity == 0 ? 4096 : builder->capacity;
  while (capacity < needed) {
    if (capacity > SIZE_MAX / 2) ono_panic("compiler text builder overflow");
    capacity *= 2;
  }
  ono_heap_reserve(capacity - builder->capacity);
  char *next = realloc(builder->bytes, capacity);
  if (!next) abort();
  builder->bytes = next;
  builder->capacity = capacity;
}

OnoVal ono_compiler_text_builder_create(OnoVal unused) {
  (void)unused;
  OnoTextBuilder *builder = ono_heap_calloc(1, sizeof(OnoTextBuilder));
  builder->magic = ONO_TEXT_BUILDER_MAGIC;
  return ono_v_int((int64_t)(uintptr_t)builder);
}

OnoVal ono_compiler_text_builder_append(OnoVal builder_value, OnoVal text) {
  OnoTextBuilder *builder = ono_compiler_text_builder(builder_value);
  size_t length = (size_t)ono_string_len(text);
  if (length > SIZE_MAX - builder->length - 1) {
    ono_panic("compiler text builder overflow");
  }
  size_t next_length = builder->length + length;
  ono_compiler_text_builder_reserve(builder, next_length + 1);
  if (length > 0) {
    memcpy(builder->bytes + builder->length, ono_as_cstr(text), length);
  }
  builder->length = next_length;
  builder->bytes[builder->length] = '\0';
  return builder_value;
}

OnoVal ono_compiler_text_builder_insert(OnoVal builder_value, OnoVal at_value,
                                         OnoVal text) {
  OnoTextBuilder *builder = ono_compiler_text_builder(builder_value);
  int64_t at_raw = ono_as_int(at_value);
  size_t length = (size_t)ono_string_len(text);
  if (at_raw < 0 || (uint64_t)at_raw > builder->length) {
    ono_panic("compiler text builder insertion outside bounds");
  }
  if (length > SIZE_MAX - builder->length - 1) {
    ono_panic("compiler text builder overflow");
  }
  size_t at = (size_t)at_raw;
  size_t next_length = builder->length + length;
  ono_compiler_text_builder_reserve(builder, next_length + 1);
  memmove(builder->bytes + at + length, builder->bytes + at,
          builder->length - at + 1);
  if (length > 0) memcpy(builder->bytes + at, ono_as_cstr(text), length);
  builder->length = next_length;
  return builder_value;
}

OnoVal ono_compiler_text_builder_length(OnoVal builder_value) {
  OnoTextBuilder *builder = ono_compiler_text_builder(builder_value);
  if (builder->length > INT64_MAX) ono_panic("compiler text builder too large");
  return ono_v_int((int64_t)builder->length);
}

OnoVal ono_compiler_text_builder_finish(OnoVal builder_value) {
  OnoTextBuilder *builder = ono_compiler_text_builder(builder_value);
  OnoVal result = ono_v_str(builder->bytes, (int64_t)builder->length);
  builder->magic = 0;
  free(builder->bytes);
  builder->bytes = NULL;
  builder->length = 0;
  builder->capacity = 0;
  return result;
}

static bool ono_is_wrapper_tag(int64_t tag) {
  int64_t outer = tag & INT64_C(0xff);
  return tag >= 0 && (outer == ONO_TAG_SOME || outer == ONO_TAG_OK ||
                      outer == ONO_TAG_ERR);
}

static int64_t ono_outer_tag(OnoVal value) {
  return ono_is_wrapper_tag(value.tag) ? value.tag & INT64_C(0xff) : value.tag;
}

static OnoVal ono_wrapper_inner(OnoVal value) {
  if (!ono_is_wrapper_tag(value.tag)) {
    ono_panic("value is not an Option or Result wrapper");
  }
  if (value.tag > INT64_C(0xff)) {
    return (OnoVal){(value.tag >> 8) - 1, value.payload};
  }
  OnoBox *box = (OnoBox *)(uintptr_t)value.payload;
  if (!box) ono_panic("wrapper contains an invalid payload");
  return box->inner;
}

static OnoVal box_inner(int64_t tag, OnoVal inner) {
  /* A wrapper has enough spare tag bits to carry the complete non-negative tag
   * of its immutable inner OnoVal. This includes offset list views and several
   * nested Result/Option layers; only values whose encoded tag would overflow
   * retain the boxed representation. */
  if (inner.tag >= 0 && inner.tag <= (INT64_MAX >> 8) - 1) {
    return (OnoVal){tag | ((inner.tag + 1) << 8), inner.payload};
  }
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

bool ono_option_is_some(OnoVal value) {
  return ono_outer_tag(value) == ONO_TAG_SOME;
}

OnoVal ono_option_unwrap(OnoVal value) {
  if (ono_outer_tag(value) != ONO_TAG_SOME) {
    ono_panic("Option unwrap requires Some");
  }
  return ono_wrapper_inner(value);
}

OnoVal ono_option_flatten(OnoVal value) {
  if (ono_outer_tag(value) == ONO_TAG_SOME || value.tag == ONO_TAG_NONE) {
    return value;
  }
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
OnoVal ono_string_contains(OnoVal s, OnoVal substring) {
  size_t source_length = (size_t)ono_string_len(s);
  size_t substring_length = (size_t)ono_string_len(substring);
  if (substring_length == 0) return ono_v_bool(true);
  if (substring_length > source_length) return ono_v_bool(false);
  const unsigned char *source = (const unsigned char *)ono_as_cstr(s);
  const unsigned char *wanted = (const unsigned char *)ono_as_cstr(substring);
  size_t last = source_length - substring_length;
  for (size_t at = 0; at <= last; at++) {
    if (memcmp(source + at, wanted, substring_length) == 0) {
      return ono_v_bool(true);
    }
  }
  return ono_v_bool(false);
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

/*
 * Format a finite IEEE-754 double using the same decimal layout thresholds as
 * ECMAScript Number::toString/JSON.stringify. For each possible significant
 * digit count, libc supplies the correctly rounded scientific candidate; the
 * first candidate that round-trips to the original bits is the shortest one.
 * We then lay those digits out without an exponent for 1e-6..1e20, matching
 * the web target. This keeps Float.toString and JSON numeric wires identical
 * without allocating intermediate runtime values.
 */
static int ono_format_finite_float(double value, char output[64]) {
  if (!isfinite(value)) return -1;
  if (value == 0.0) {
    output[0] = '0';
    output[1] = '\0';
    return 1;
  }

  bool negative = signbit(value);
  double magnitude = negative ? -value : value;
  char scientific[64];
  int significant = 17;
  for (int digits = 1; digits <= 17; digits++) {
    int written = snprintf(scientific, sizeof scientific, "%.*e", digits - 1,
                           magnitude);
    if (written <= 0 || (size_t)written >= sizeof scientific) return -1;
    char *end = NULL;
    double parsed = strtod(scientific, &end);
    if (end && *end == '\0' && float_to_bits(parsed) == float_to_bits(magnitude)) {
      significant = digits;
      break;
    }
  }

  int written = snprintf(scientific, sizeof scientific, "%.*e", significant - 1,
                         magnitude);
  if (written <= 0 || (size_t)written >= sizeof scientific) return -1;
  char *exponent_at = strchr(scientific, 'e');
  if (!exponent_at) return -1;
  char *exponent_end = NULL;
  long exponent = strtol(exponent_at + 1, &exponent_end, 10);
  if (!exponent_end || *exponent_end != '\0' || exponent < -400 || exponent > 400)
    return -1;

  char digits[18];
  int digit_count = 0;
  for (char *cursor = scientific; cursor < exponent_at; cursor++) {
    if (*cursor >= '0' && *cursor <= '9') digits[digit_count++] = *cursor;
  }
  if (digit_count != significant) return -1;

  int at = 0;
  if (negative) output[at++] = '-';
  long decimal_position = exponent + 1;
  if (decimal_position > 0 && decimal_position <= 21) {
    if (decimal_position >= digit_count) {
      for (int i = 0; i < digit_count; i++) output[at++] = digits[i];
      for (long i = digit_count; i < decimal_position; i++) output[at++] = '0';
    } else {
      for (long i = 0; i < decimal_position; i++) output[at++] = digits[i];
      output[at++] = '.';
      for (int i = (int)decimal_position; i < digit_count; i++)
        output[at++] = digits[i];
    }
  } else if (decimal_position <= 0 && decimal_position > -6) {
    output[at++] = '0';
    output[at++] = '.';
    for (long i = 0; i < -decimal_position; i++) output[at++] = '0';
    for (int i = 0; i < digit_count; i++) output[at++] = digits[i];
  } else {
    output[at++] = digits[0];
    if (digit_count > 1) {
      output[at++] = '.';
      for (int i = 1; i < digit_count; i++) output[at++] = digits[i];
    }
    output[at++] = 'e';
    if (exponent >= 0) output[at++] = '+';
    int exponent_written = snprintf(output + at, 64 - (size_t)at, "%ld", exponent);
    if (exponent_written <= 0 || exponent_written >= 64 - at) return -1;
    at += exponent_written;
  }
  if (at >= 64) return -1;
  output[at] = '\0';
  return at;
}

OnoVal ono_float_toString(OnoVal value) {
  if (value.tag != ONO_TAG_FLOAT) ono_panic("Float.toString expected Float");
  char output[64];
  int length = ono_format_finite_float(ono_as_float(value), output);
  if (length < 0) ono_panic("non-finite Float invariant");
  return ono_v_str(output, length);
}

OnoVal ono_float_literalIsFinite(OnoVal text) {
  const char *source = ono_as_cstr(text);
  char *end = NULL;
  double value = strtod(source, &end);
  return ono_v_bool(end != source && *end == '\0' && isfinite(value));
}

void ono_panic(const char *msg) {
  fprintf(stderr, "ono panic: %s\n", msg ? msg : "(null)");
#if defined(__APPLE__) || defined(__linux__)
  void *frames[32];
  int frame_count = backtrace(frames, 32);
  backtrace_symbols_fd(frames, frame_count, STDERR_FILENO);
#endif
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
#if defined(__APPLE__) || defined(__linux__)
  void *frames[32];
  int frame_count = backtrace(frames, 32);
  backtrace_symbols_fd(frames, frame_count, STDERR_FILENO);
#endif
  abort();
}

void ono_panic_val(OnoVal value) {
  OnoVal message = ono_inspect(value);
  fprintf(stderr, "ono panic: %s\n", ono_as_cstr(message));
  abort();
}

OnoVal ono_field(OnoVal base, const char *name) {
  int64_t outer = ono_outer_tag(base);
  if (outer == ONO_TAG_SOME || outer == ONO_TAG_OK || outer == ONO_TAG_ERR) {
    if (name && strcmp(name, "value") == 0) {
      return ono_wrapper_inner(base);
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
  if (ono_outer_tag(option) != ONO_TAG_SOME) {
    ono_panic("?. requires an Option value");
  }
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
  int64_t at = offset + i;
  if (L->cache) {
    ono_list_cache_touch(L->cache);
    return L->cache->items[at];
  }
  /* A suffix view's logical head can be deep inside its physical root. Test
   * the physical index so recursive head/tail scans become O(n), not O(n²). */
  if (L->kind != ONO_LIST_ARRAY && at != 0 && at != L->len - 1) {
    if (L->deep_accesses < UINT32_MAX) L->deep_accesses++;
    if (L->deep_accesses >= 2) {
      OnoVal *cached = ono_list_try_cache(L);
      if (cached) return cached[at];
    }
  }
  /* Lookup walks the persistent spine without installing a flat cache. A
   * cache on every historical prepend/append root retained O(n²) copies in
   * long-lived compiler processes because Ono values currently have process
   * lifetime. The walk is iterative and allocations stay O(1). */
  while (L) {
    if (at < 0 || at >= L->len) return ono_v_none();
    if (L->cache) {
      ono_list_cache_touch(L->cache);
      return L->cache->items[at];
    }
    switch (L->kind) {
      case ONO_LIST_ARRAY:
        return L->items ? L->items[at] : ono_v_none();
      case ONO_LIST_PREPEND:
        if (at == 0) return L->item;
        at--;
        L = L->base;
        break;
      case ONO_LIST_APPEND:
        if (at == L->len - 1) return L->item;
        L = L->base;
        break;
      case ONO_LIST_SLICE:
        at += L->offset;
        L = L->base;
        break;
    }
  }
  return ono_v_none();
}
int64_t ono_list_len(OnoVal list) {
  if (!ono_val_is_list(list)) return 0;
  OnoList *L = (OnoList *)(uintptr_t)list.payload;
  int64_t offset = ono_list_value_offset(list);
  return L && offset <= L->len ? L->len - offset : 0;
}

/* Persistent nodes store a node pointer rather than an OnoVal. Preserve an
 * offset view as one O(1) slice node when it becomes a prepend/append base.
 * Materializing here made ordinary recursive `map`-shaped code quadratic:
 * every `[head, ...tail]` step produced an offset view and rebuilding the
 * result copied the complete remaining tail. On large module graphs that one
 * mistake accounted for hundreds of MiB of duplicate flat-list arrays. */
static OnoList *ono_list_node_for_base(OnoVal list) {
  if (!ono_val_is_list(list)) return &ono_empty_list;
  OnoList *source = (OnoList *)(uintptr_t)list.payload;
  int64_t offset = ono_list_value_offset(list);
  if (!source || source->len == 0) return &ono_empty_list;
  if (offset == 0) return source;
  int64_t n = ono_list_len(list);
  OnoList *view = ono_list_new(ONO_LIST_SLICE, n);
  view->base = source;
  view->offset = offset;
  return view;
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
  int64_t inspected_tag = ono_outer_tag(value);
  switch (inspected_tag) {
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
      const char *name = inspected_tag == ONO_TAG_SOME ? "Some" :
                         inspected_tag == ONO_TAG_OK ? "Ok" : "Err";
      ono_inspect_append(out, name);
      ono_inspect_append(out, "(");
      ono_inspect_value(out, ono_wrapper_inner(value), depth + 1);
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
  int64_t outer = ono_outer_tag(v);
  if (strcmp(name, "Some") == 0) return outer == ONO_TAG_SOME;
  if (strcmp(name, "Ok") == 0) return outer == ONO_TAG_OK;
  if (strcmp(name, "Err") == 0) return outer == ONO_TAG_ERR;
  if (v.tag == ONO_TAG_ADT || v.tag == ONO_TAG_REC) {
    OnoRec *r = (OnoRec *)(uintptr_t)v.payload;
    return r && r->schema->name && strcmp(r->schema->name, name) == 0;
  }
  return false;
}
OnoVal ono_tag_arg(OnoVal v, int64_t i) {
  int64_t outer = ono_outer_tag(v);
  if (outer == ONO_TAG_SOME || outer == ONO_TAG_OK || outer == ONO_TAG_ERR) {
    if (i == 0) {
      return ono_wrapper_inner(v);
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
  int64_t outer_a = ono_outer_tag(a);
  int64_t outer_b = ono_outer_tag(b);
  if (outer_a != outer_b) return ono_v_bool(false);
  if (ono_is_wrapper_tag(a.tag) || ono_is_wrapper_tag(b.tag)) {
    return ono_rt_eq(ono_tag_arg(a, 0), ono_tag_arg(b, 0));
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
  if (ono_outer_tag(v) == ONO_TAG_OK) {
    OnoVal inner = ono_wrapper_inner(v);
    if (inner.tag == ONO_TAG_INT) return (int)inner.payload;
    return 0;
  }
  if (ono_outer_tag(v) == ONO_TAG_ERR) {
    OnoVal detail = ono_inspect(ono_wrapper_inner(v));
    fprintf(stderr, "ono main returned Err: %s\n", ono_as_cstr(detail));
    return 1;
  }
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

OnoVal ono_posix_path_canonicalize(OnoVal path) {
  OnoVal source = ono_path_string(path);
  char *resolved = realpath(ono_as_cstr(source), NULL);
  if (!resolved) {
    return ono_system_errno_result("path.canonicalize", source, errno);
  }
  OnoVal result = ono_path_record(ono_v_str(resolved, (int64_t)strlen(resolved)));
  free(resolved);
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

/* ── Bounded nonblocking TCP reactor ─────────────────────────────────── */

typedef enum {
  ONO_NET_FREE = 0,
  ONO_NET_LISTENER,
  ONO_NET_PENDING,
  ONO_NET_CONNECTION,
  ONO_NET_READ_CHANNEL,
  ONO_NET_WRITE_CHANNEL,
  ONO_NET_BACKGROUND,
} OnoNetKind;

typedef struct {
  int descriptor;
  uint32_t generation;
  OnoNetKind kind;
  short interest;
  int64_t active_index;
  void *owner;
  void (*cancel_owner)(void *);
} OnoNetSlot;

typedef struct {
  size_t capacity;
  size_t active_count;
  OnoNetSlot *slots;
  int64_t *active_slots;
  struct pollfd *poll_descriptors;
} OnoNetReactor;

static OnoVal ono_net_reactor_value(OnoNetReactor *reactor) {
  const char *keys[1] = {"identity"};
  OnoVal values[1] = {ono_v_int((int64_t)(uintptr_t)reactor)};
  return ono_v_rec("Reactor", keys, values, 1);
}

static OnoNetReactor *ono_net_reactor(OnoVal value) {
  return (OnoNetReactor *)(uintptr_t)ono_as_int(ono_field(value, "identity"));
}

static OnoVal ono_net_token(const char *constructor, OnoNetReactor *reactor,
                            int64_t slot) {
  const char *keys[3] = {"reactor", "registration", "generation"};
  OnoVal values[3] = {
    ono_v_int((int64_t)(uintptr_t)reactor),
    ono_v_int(slot),
    ono_v_int((int64_t)reactor->slots[slot].generation),
  };
  return ono_v_rec(constructor, keys, values, 3);
}

static OnoVal ono_net_error(const char *kind, const char *operation,
                            int code, const char *message) {
  return ono_system_error_value(kind, operation, ono_v_unit(), code, message);
}

static OnoVal ono_net_errno(const char *operation, int code) {
  return ono_system_errno_value(operation, ono_v_unit(), code);
}

static OnoVal ono_net_step_error(const char *constructor, OnoVal reactor,
                                 OnoVal error) {
  const char *keys[2] = {"reactor", "error"};
  OnoVal values[2] = {reactor, error};
  return ono_v_rec(constructor, keys, values, 2);
}

static bool ono_net_token_slot(OnoNetReactor *reactor, OnoVal token,
                               OnoNetKind expected, int64_t *slot_out) {
  if (!reactor) return false;
  if ((uintptr_t)ono_as_int(ono_field(token, "reactor")) != (uintptr_t)reactor) {
    return false;
  }
  int64_t slot = ono_as_int(ono_field(token, "registration"));
  int64_t generation = ono_as_int(ono_field(token, "generation"));
  if (slot < 0 || (size_t)slot >= reactor->capacity) return false;
  OnoNetSlot *candidate = &reactor->slots[slot];
  if (candidate->kind != expected || candidate->generation != (uint32_t)generation) {
    return false;
  }
  *slot_out = slot;
  return true;
}

static int64_t ono_net_register(OnoNetReactor *reactor, int descriptor,
                                OnoNetKind kind, short interest) {
  if (reactor->active_count >= reactor->capacity) return -1;
  for (size_t i = 0; i < reactor->capacity; i++) {
    OnoNetSlot *slot = &reactor->slots[i];
    if (slot->kind != ONO_NET_FREE) continue;
    if (++slot->generation == 0) ++slot->generation;
    slot->descriptor = descriptor;
    slot->kind = kind;
    slot->interest = interest;
    slot->active_index = (int64_t)reactor->active_count;
    slot->owner = NULL;
    slot->cancel_owner = NULL;
    reactor->active_slots[reactor->active_count++] = (int64_t)i;
    return (int64_t)i;
  }
  return -1;
}

static void ono_net_unregister(OnoNetReactor *reactor, int64_t slot_index) {
  OnoNetSlot *slot = &reactor->slots[slot_index];
  size_t active_index = (size_t)slot->active_index;
  size_t last_index = reactor->active_count - 1;
  if (active_index != last_index) {
    int64_t moved = reactor->active_slots[last_index];
    reactor->active_slots[active_index] = moved;
    reactor->slots[moved].active_index = (int64_t)active_index;
  }
  reactor->active_count--;
  slot->descriptor = -1;
  slot->kind = ONO_NET_FREE;
  slot->interest = 0;
  slot->active_index = -1;
  slot->owner = NULL;
  slot->cancel_owner = NULL;
}

static void ono_net_configure_descriptor(int descriptor) {
  ono_stream_set_cloexec(descriptor);
  ono_stream_set_nonblocking(descriptor);
  ono_stream_disable_sigpipe(descriptor);
}

static int ono_net_open_bound(OnoVal address, int backlog, int *error_out) {
  OnoVal host_value = ono_field(address, "host");
  const char *host = ono_as_cstr(host_value);
  int64_t port = ono_as_int(ono_field(address, "port"));
  char service[6];
  (void)snprintf(service, sizeof service, "%lld", (long long)port);
  struct addrinfo hints;
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_flags = AI_PASSIVE;
  struct addrinfo *addresses = NULL;
  int resolved = getaddrinfo(host[0] == '\0' ? NULL : host, service, &hints, &addresses);
  if (resolved != 0) {
    *error_out = EINVAL;
    return -1;
  }
  int descriptor = -1;
  int last_error = EADDRNOTAVAIL;
  for (struct addrinfo *candidate = addresses; candidate; candidate = candidate->ai_next) {
    descriptor = socket(candidate->ai_family, candidate->ai_socktype, candidate->ai_protocol);
    if (descriptor < 0) {
      last_error = errno;
      continue;
    }
    int enabled = 1;
    (void)setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &enabled, sizeof enabled);
    if (candidate->ai_family == AF_INET6) {
      int dual_stack = 0;
      (void)setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY,
                       &dual_stack, sizeof dual_stack);
    }
    ono_net_configure_descriptor(descriptor);
    if (bind(descriptor, candidate->ai_addr, candidate->ai_addrlen) == 0
        && listen(descriptor, backlog) == 0) {
      break;
    }
    last_error = errno;
    (void)close(descriptor);
    descriptor = -1;
  }
  freeaddrinfo(addresses);
  *error_out = descriptor < 0 ? last_error : 0;
  return descriptor;
}

OnoVal ono_posix_net_create(OnoVal capacity_value) {
  int64_t capacity = ono_as_int(ono_field(capacity_value, "value"));
  if (capacity < 1 || capacity > 65536) {
    return ono_v_err(ono_net_error("InvalidInput", "net.create", EINVAL,
                                   "capacity must be between 1 and 65536"));
  }
  OnoNetReactor *reactor = calloc(1, sizeof *reactor);
  if (!reactor) {
    return ono_v_err(ono_net_error("ResourceLimit", "net.create", ENOMEM,
                                   "cannot allocate reactor"));
  }
  reactor->capacity = (size_t)capacity;
  reactor->slots = calloc((size_t)capacity, sizeof *reactor->slots);
  reactor->active_slots = malloc((size_t)capacity * sizeof *reactor->active_slots);
  reactor->poll_descriptors = malloc((size_t)capacity * sizeof *reactor->poll_descriptors);
  if (!reactor->slots || !reactor->active_slots || !reactor->poll_descriptors) {
    free(reactor->poll_descriptors);
    free(reactor->active_slots);
    free(reactor->slots);
    free(reactor);
    return ono_v_err(ono_net_error("ResourceLimit", "net.create", ENOMEM,
                                   "cannot allocate bounded reactor storage"));
  }
  for (int64_t i = 0; i < capacity; i++) {
    reactor->slots[i].descriptor = -1;
    reactor->slots[i].active_index = -1;
  }
  return ono_v_ok(ono_net_reactor_value(reactor));
}

OnoVal ono_posix_net_listen(OnoVal reactor_value, OnoVal address, OnoVal backlog_value) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int backlog = (int)ono_as_int(ono_field(backlog_value, "value"));
  int error_code = 0;
  int descriptor = ono_net_open_bound(address, backlog, &error_code);
  if (descriptor < 0) {
    return ono_net_step_error("ListenFailed", reactor_value,
                              ono_net_errno("net.listen", error_code));
  }
  int64_t slot = ono_net_register(reactor, descriptor, ONO_NET_LISTENER, POLLIN);
  if (slot < 0) {
    (void)close(descriptor);
    return ono_net_step_error(
      "ListenFailed", reactor_value,
      ono_net_error("ResourceLimit", "net.listen", 0, "reactor capacity exhausted"));
  }
  const char *keys[2] = {"reactor", "listener"};
  OnoVal values[2] = {reactor_value, ono_net_token("Listener", reactor, slot)};
  return ono_v_rec("Listening", keys, values, 2);
}

OnoVal ono_posix_net_connect(OnoVal reactor_value, OnoVal address) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  OnoVal host_value = ono_field(address, "host");
  const char *host = ono_as_cstr(host_value);
  int64_t port = ono_as_int(ono_field(address, "port"));
  char service[6];
  (void)snprintf(service, sizeof service, "%lld", (long long)port);
  struct addrinfo hints;
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  struct addrinfo *addresses = NULL;
  int resolved = getaddrinfo(host, service, &hints, &addresses);
  if (resolved != 0) {
    return ono_net_step_error(
      "ConnectFailed", reactor_value,
      ono_net_error("InvalidInput", "net.connect", EINVAL, gai_strerror(resolved)));
  }
  int descriptor = -1;
  int last_error = ECONNREFUSED;
  bool connected = false;
  for (struct addrinfo *candidate = addresses; candidate; candidate = candidate->ai_next) {
    descriptor = socket(candidate->ai_family, candidate->ai_socktype, candidate->ai_protocol);
    if (descriptor < 0) {
      last_error = errno;
      continue;
    }
    ono_net_configure_descriptor(descriptor);
    if (connect(descriptor, candidate->ai_addr, candidate->ai_addrlen) == 0) {
      connected = true;
      break;
    }
    last_error = errno;
    if (last_error == EINPROGRESS) break;
    (void)close(descriptor);
    descriptor = -1;
  }
  freeaddrinfo(addresses);
  if (descriptor < 0) {
    return ono_net_step_error("ConnectFailed", reactor_value,
                              ono_net_errno("net.connect", last_error));
  }
  OnoNetKind kind = connected ? ONO_NET_CONNECTION : ONO_NET_PENDING;
  short interest = connected ? POLLIN : POLLOUT;
  int64_t slot = ono_net_register(reactor, descriptor, kind, interest);
  if (slot < 0) {
    (void)close(descriptor);
    return ono_net_step_error(
      "ConnectFailed", reactor_value,
      ono_net_error("ResourceLimit", "net.connect", 0, "reactor capacity exhausted"));
  }
  const char *keys[2] = {"reactor", "connection"};
  OnoVal values[2] = {
    reactor_value,
    ono_net_token(connected ? "Connection" : "PendingConnection", reactor, slot),
  };
  return ono_v_rec(connected ? "ConnectedImmediately" : "Connecting", keys, values, 2);
}

OnoVal ono_posix_net_finish_connect(OnoVal reactor_value, OnoVal token) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, token, ONO_NET_PENDING, &slot)) {
    return ono_net_step_error(
      "FinishConnectFailed", reactor_value,
      ono_net_error("InvalidInput", "net.finishConnect", EINVAL,
                    "pending connection key is stale or belongs to another reactor"));
  }
  int socket_error = 0;
  socklen_t length = sizeof socket_error;
  if (getsockopt(reactor->slots[slot].descriptor, SOL_SOCKET, SO_ERROR,
                 &socket_error, &length) != 0) {
    socket_error = errno;
  }
  if (socket_error == EINPROGRESS || socket_error == EALREADY) {
    const char *keys[2] = {"reactor", "connection"};
    OnoVal values[2] = {reactor_value, token};
    return ono_v_rec("ConnectStillPending", keys, values, 2);
  }
  if (socket_error != 0) {
    (void)close(reactor->slots[slot].descriptor);
    ono_net_unregister(reactor, slot);
    return ono_net_step_error("FinishConnectFailed", reactor_value,
                              ono_net_errno("net.finishConnect", socket_error));
  }
  reactor->slots[slot].kind = ONO_NET_CONNECTION;
  reactor->slots[slot].interest = POLLIN;
  const char *keys[2] = {"reactor", "connection"};
  OnoVal values[2] = {
    reactor_value,
    ono_net_token("Connection", reactor, slot),
  };
  return ono_v_rec("Connected", keys, values, 2);
}

OnoVal ono_posix_net_wait(OnoVal reactor_value, OnoVal timeout_value) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t timeout = ono_as_int(ono_field(timeout_value, "milliseconds"));
  if (!reactor || timeout < 0 || timeout > 86400000) {
    return ono_net_step_error(
      "WaitFailed", reactor_value,
      ono_net_error("InvalidInput", "net.wait", EINVAL,
                    "invalid reactor or timeout"));
  }
  for (size_t i = 0; i < reactor->active_count; i++) {
    int64_t slot = reactor->active_slots[i];
    reactor->poll_descriptors[i].fd = reactor->slots[slot].descriptor;
    reactor->poll_descriptors[i].events = reactor->slots[slot].interest;
    reactor->poll_descriptors[i].revents = 0;
  }
  int result;
  do {
    result = poll(reactor->poll_descriptors, (nfds_t)reactor->active_count,
                  (int)timeout);
  } while (result < 0 && errno == EINTR);
  if (result < 0) {
    return ono_net_step_error("WaitFailed", reactor_value,
                              ono_net_errno("net.wait", errno));
  }
  if (result == 0) {
    const char *keys[1] = {"reactor"};
    OnoVal values[1] = {reactor_value};
    return ono_v_rec("WaitTimedOut", keys, values, 1);
  }
  for (size_t i = 0; i < reactor->active_count; i++) {
    short revents = reactor->poll_descriptors[i].revents;
    if (revents == 0) continue;
    int64_t slot = reactor->active_slots[i];
    OnoNetSlot *registration = &reactor->slots[slot];
    OnoVal event;
    if (registration->kind == ONO_NET_LISTENER) {
      const char *keys[1] = {"listener"};
      OnoVal values[1] = {ono_net_token("Listener", reactor, slot)};
      event = ono_v_rec("ListenerReady", keys, values, 1);
    } else if (registration->kind == ONO_NET_PENDING) {
      const char *keys[1] = {"connection"};
      OnoVal values[1] = {ono_net_token("PendingConnection", reactor, slot)};
      event = ono_v_rec("PendingConnectionReady", keys, values, 1);
    } else if (registration->kind == ONO_NET_CONNECTION) {
      const char *keys[4] = {"connection", "readable", "writable", "closed"};
      OnoVal values[4] = {
        ono_net_token("Connection", reactor, slot),
        ono_v_bool((revents & POLLIN) != 0),
        ono_v_bool((revents & POLLOUT) != 0),
        ono_v_bool((revents & (POLLHUP | POLLERR | POLLNVAL)) != 0),
      };
      event = ono_v_rec("ConnectionReady", keys, values, 4);
    } else if (registration->kind == ONO_NET_READ_CHANNEL) {
      const char *keys[2] = {"channel", "closed"};
      OnoVal values[2] = {
        ono_net_token("ReadChannel", reactor, slot),
        ono_v_bool((revents & (POLLHUP | POLLERR | POLLNVAL)) != 0),
      };
      event = ono_v_rec("ReadChannelReady", keys, values, 2);
    } else if (registration->kind == ONO_NET_WRITE_CHANNEL) {
      const char *keys[2] = {"channel", "closed"};
      OnoVal values[2] = {
        ono_net_token("WriteChannel", reactor, slot),
        ono_v_bool((revents & (POLLHUP | POLLERR | POLLNVAL)) != 0),
      };
      event = ono_v_rec("WriteChannelReady", keys, values, 2);
    } else {
      const char *keys[1] = {"task"};
      OnoVal values[1] = {ono_net_token("BackgroundTask", reactor, slot)};
      event = ono_v_rec("BackgroundReady", keys, values, 1);
    }
    const char *keys[2] = {"reactor", "event"};
    OnoVal values[2] = {reactor_value, event};
    return ono_v_rec("Ready", keys, values, 2);
  }
  return ono_net_step_error(
    "WaitFailed", reactor_value,
    ono_net_error("Other", "net.wait", 0, "poll returned without an event"));
}

OnoVal ono_posix_net_accept(OnoVal reactor_value, OnoVal listener) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t listener_slot = -1;
  if (!ono_net_token_slot(reactor, listener, ONO_NET_LISTENER, &listener_slot)) {
    return ono_net_step_error(
      "AcceptFailed", reactor_value,
      ono_net_error("InvalidInput", "net.accept", EINVAL,
                    "listener key is stale or belongs to another reactor"));
  }
  int descriptor;
  do {
    descriptor = accept(reactor->slots[listener_slot].descriptor, NULL, NULL);
  } while (descriptor < 0 && errno == EINTR);
  if (descriptor < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
    const char *keys[1] = {"reactor"};
    OnoVal values[1] = {reactor_value};
    return ono_v_rec("AcceptWouldBlock", keys, values, 1);
  }
  if (descriptor < 0) {
    return ono_net_step_error("AcceptFailed", reactor_value,
                              ono_net_errno("net.accept", errno));
  }
  ono_net_configure_descriptor(descriptor);
  int64_t slot = ono_net_register(reactor, descriptor, ONO_NET_CONNECTION, POLLIN);
  if (slot < 0) {
    (void)close(descriptor);
    return ono_net_step_error(
      "AcceptFailed", reactor_value,
      ono_net_error("ResourceLimit", "net.accept", 0, "reactor capacity exhausted"));
  }
  const char *keys[2] = {"reactor", "connection"};
  OnoVal values[2] = {reactor_value, ono_net_token("Connection", reactor, slot)};
  return ono_v_rec("Accepted", keys, values, 2);
}

OnoVal ono_posix_net_local_port(OnoVal reactor_value, OnoVal listener) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, listener, ONO_NET_LISTENER, &slot)) {
    return ono_net_step_error(
      "LocalPortFailed", reactor_value,
      ono_net_error("InvalidInput", "net.localPort", EINVAL,
                    "listener key is stale or belongs to another reactor"));
  }
  struct sockaddr_storage address;
  socklen_t length = sizeof address;
  if (getsockname(reactor->slots[slot].descriptor,
                  (struct sockaddr *)&address, &length) != 0) {
    return ono_net_step_error("LocalPortFailed", reactor_value,
                              ono_net_errno("net.localPort", errno));
  }
  int port = address.ss_family == AF_INET
    ? ntohs(((struct sockaddr_in *)&address)->sin_port)
    : address.ss_family == AF_INET6
      ? ntohs(((struct sockaddr_in6 *)&address)->sin6_port) : 0;
  if (port == 0) {
    return ono_net_step_error(
      "LocalPortFailed", reactor_value,
      ono_net_error("Other", "net.localPort", 0,
                    "listener has an unsupported local address family"));
  }
  const char *keys[2] = {"reactor", "port"};
  OnoVal values[2] = {reactor_value, ono_v_int(port)};
  return ono_v_rec("LocalPort", keys, values, 2);
}

OnoVal ono_posix_net_read(OnoVal reactor_value, OnoVal connection,
                          OnoVal maximum_bytes) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, connection, ONO_NET_CONNECTION, &slot)) {
    return ono_net_step_error(
      "ReadFailed", reactor_value,
      ono_net_error("InvalidInput", "net.read", EINVAL,
                    "connection key is stale or belongs to another reactor"));
  }
  int64_t maximum = ono_as_int(maximum_bytes);
  if (maximum < 1 || maximum > 64 * 1024 * 1024) {
    return ono_net_step_error(
      "ReadFailed", reactor_value,
      ono_net_error("InvalidInput", "net.read", EINVAL,
                    "maximumBytes must be between 1 and 67108864"));
  }
  char *buffer = malloc((size_t)maximum);
  if (!buffer) {
    return ono_net_step_error(
      "ReadFailed", reactor_value,
      ono_net_error("ResourceLimit", "net.read", ENOMEM, "cannot allocate read buffer"));
  }
  ssize_t count;
  do {
    count = read(reactor->slots[slot].descriptor, buffer, (size_t)maximum);
  } while (count < 0 && errno == EINTR);
  if (count > 0) {
    OnoVal bytes = ono_v_str(buffer, count);
    free(buffer);
    const char *keys[2] = {"reactor", "bytes"};
    OnoVal values[2] = {reactor_value, bytes};
    return ono_v_rec("ReadData", keys, values, 2);
  }
  free(buffer);
  if (count == 0) {
    const char *keys[1] = {"reactor"};
    OnoVal values[1] = {reactor_value};
    return ono_v_rec("ReadEnd", keys, values, 1);
  }
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    const char *keys[1] = {"reactor"};
    OnoVal values[1] = {reactor_value};
    return ono_v_rec("ReadWouldBlock", keys, values, 1);
  }
  return ono_net_step_error("ReadFailed", reactor_value,
                            ono_net_errno("net.read", errno));
}

OnoVal ono_posix_net_write(OnoVal reactor_value, OnoVal connection, OnoVal contents) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, connection, ONO_NET_CONNECTION, &slot)) {
    return ono_net_step_error(
      "WriteFailed", reactor_value,
      ono_net_error("InvalidInput", "net.write", EINVAL,
                    "connection key is stale or belongs to another reactor"));
  }
  ssize_t count;
  do {
#ifdef MSG_NOSIGNAL
    count = send(reactor->slots[slot].descriptor, ono_as_cstr(contents),
                 (size_t)ono_string_len(contents), MSG_NOSIGNAL);
#else
    count = write(reactor->slots[slot].descriptor, ono_as_cstr(contents),
                  (size_t)ono_string_len(contents));
#endif
  } while (count < 0 && errno == EINTR);
  if (count >= 0) {
    const char *keys[2] = {"reactor", "bytesWritten"};
    OnoVal values[2] = {reactor_value, ono_v_int(count)};
    return ono_v_rec("WriteProgress", keys, values, 2);
  }
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    const char *keys[1] = {"reactor"};
    OnoVal values[1] = {reactor_value};
    return ono_v_rec("WriteWouldBlock", keys, values, 1);
  }
  return ono_net_step_error("WriteFailed", reactor_value,
                            ono_net_errno("net.write", errno));
}

OnoVal ono_posix_net_watch(OnoVal reactor_value, OnoVal connection, OnoVal interest) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, connection, ONO_NET_CONNECTION, &slot)) {
    return ono_net_step_error(
      "WatchFailed", reactor_value,
      ono_net_error("InvalidInput", "net.watch", EINVAL,
                    "connection key is stale or belongs to another reactor"));
  }
  reactor->slots[slot].interest = ono_is_tag(interest, "Paused") ? 0
    : ono_is_tag(interest, "Readable") ? POLLIN
    : ono_is_tag(interest, "Writable") ? POLLOUT : POLLIN | POLLOUT;
  const char *keys[1] = {"reactor"};
  OnoVal values[1] = {reactor_value};
  return ono_v_rec("Watching", keys, values, 1);
}

static OnoVal ono_net_close_registration(OnoVal reactor_value, OnoVal token,
                                         OnoNetKind expected, const char *operation) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, token, expected, &slot)) {
    return ono_net_step_error(
      "RegistrationCloseFailed", reactor_value,
      ono_net_error("InvalidInput", operation, EINVAL,
                    "registration key is stale or belongs to another reactor"));
  }
  int descriptor = reactor->slots[slot].descriptor;
  ono_net_unregister(reactor, slot);
  if (close(descriptor) != 0) {
    return ono_net_step_error("RegistrationCloseFailed", reactor_value,
                              ono_net_errno(operation, errno));
  }
  const char *keys[1] = {"reactor"};
  OnoVal values[1] = {reactor_value};
  return ono_v_rec("RegistrationClosed", keys, values, 1);
}

OnoVal ono_posix_net_close_listener(OnoVal reactor, OnoVal listener) {
  return ono_net_close_registration(reactor, listener, ONO_NET_LISTENER,
                                    "net.closeListener");
}

OnoVal ono_posix_net_close_pending(OnoVal reactor, OnoVal connection) {
  return ono_net_close_registration(reactor, connection, ONO_NET_PENDING,
                                    "net.closePending");
}

OnoVal ono_posix_net_close_connection(OnoVal reactor, OnoVal connection) {
  return ono_net_close_registration(reactor, connection, ONO_NET_CONNECTION,
                                    "net.closeConnection");
}

static OnoVal ono_net_adopt_stream(OnoVal reactor_value, OnoVal stream,
                                   OnoNetKind kind, const char *token_name,
                                   const char *success_name,
                                   const char *failure_name,
                                   const char *operation) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int descriptor = ono_stream_descriptor(stream);
  if (!reactor || descriptor < 0) {
    const char *keys[3] = {"reactor", "stream", "error"};
    OnoVal values[3] = {
      reactor_value, stream,
      ono_net_error("InvalidInput", operation, EINVAL, "invalid reactor or stream"),
    };
    return ono_v_rec(failure_name, keys, values, 3);
  }
  ono_net_configure_descriptor(descriptor);
  short interest = kind == ONO_NET_READ_CHANNEL ? POLLIN : 0;
  int64_t slot = ono_net_register(reactor, descriptor, kind, interest);
  if (slot < 0) {
    const char *keys[3] = {"reactor", "stream", "error"};
    OnoVal values[3] = {
      reactor_value, stream,
      ono_net_error("ResourceLimit", operation, 0, "reactor capacity exhausted"),
    };
    return ono_v_rec(failure_name, keys, values, 3);
  }
  const char *keys[2] = {"reactor", "channel"};
  OnoVal values[2] = {reactor_value, ono_net_token(token_name, reactor, slot)};
  return ono_v_rec(success_name, keys, values, 2);
}

OnoVal ono_posix_net_adopt_read(OnoVal reactor, OnoVal stream) {
  return ono_net_adopt_stream(reactor, stream, ONO_NET_READ_CHANNEL,
                              "ReadChannel", "ReadChannelAdopted",
                              "ReadChannelAdoptFailed", "net.adoptRead");
}

OnoVal ono_posix_net_adopt_write(OnoVal reactor, OnoVal stream) {
  return ono_net_adopt_stream(reactor, stream, ONO_NET_WRITE_CHANNEL,
                              "WriteChannel", "WriteChannelAdopted",
                              "WriteChannelAdoptFailed", "net.adoptWrite");
}

OnoVal ono_posix_net_read_channel(OnoVal reactor_value, OnoVal channel,
                                  OnoVal maximum_bytes) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, channel, ONO_NET_READ_CHANNEL, &slot)) {
    return ono_net_step_error(
      "ChannelReadFailed", reactor_value,
      ono_net_error("InvalidInput", "net.readChannel", EINVAL,
                    "read channel key is stale or belongs to another reactor"));
  }
  int64_t maximum = ono_as_int(maximum_bytes);
  if (maximum < 1 || maximum > 64 * 1024 * 1024) {
    return ono_net_step_error(
      "ChannelReadFailed", reactor_value,
      ono_net_error("InvalidInput", "net.readChannel", EINVAL,
                    "maximumBytes must be between 1 and 67108864"));
  }
  char *buffer = malloc((size_t)maximum);
  if (!buffer) {
    return ono_net_step_error(
      "ChannelReadFailed", reactor_value,
      ono_net_error("ResourceLimit", "net.readChannel", ENOMEM,
                    "cannot allocate read buffer"));
  }
  ssize_t count;
  do {
    count = read(reactor->slots[slot].descriptor, buffer, (size_t)maximum);
  } while (count < 0 && errno == EINTR);
  if (count > 0) {
    OnoVal bytes = ono_v_str(buffer, count);
    free(buffer);
    const char *keys[2] = {"reactor", "bytes"};
    OnoVal values[2] = {reactor_value, bytes};
    return ono_v_rec("ChannelReadData", keys, values, 2);
  }
  free(buffer);
  const char *keys[1] = {"reactor"};
  OnoVal values[1] = {reactor_value};
  if (count == 0) return ono_v_rec("ChannelReadEnd", keys, values, 1);
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    return ono_v_rec("ChannelReadWouldBlock", keys, values, 1);
  }
  return ono_net_step_error("ChannelReadFailed", reactor_value,
                            ono_net_errno("net.readChannel", errno));
}

OnoVal ono_posix_net_write_channel(OnoVal reactor_value, OnoVal channel,
                                   OnoVal contents) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, channel, ONO_NET_WRITE_CHANNEL, &slot)) {
    return ono_net_step_error(
      "ChannelWriteFailed", reactor_value,
      ono_net_error("InvalidInput", "net.writeChannel", EINVAL,
                    "write channel key is stale or belongs to another reactor"));
  }
  int64_t length = ono_string_len(contents);
  ssize_t count;
  do {
    count = write(reactor->slots[slot].descriptor, ono_as_cstr(contents),
                  (size_t)(length < 0 ? 0 : length));
  } while (count < 0 && errno == EINTR);
  if (count >= 0) {
    const char *keys[2] = {"reactor", "bytesWritten"};
    OnoVal values[2] = {reactor_value, ono_v_int(count)};
    return ono_v_rec("ChannelWriteProgress", keys, values, 2);
  }
  const char *keys[1] = {"reactor"};
  OnoVal values[1] = {reactor_value};
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    return ono_v_rec("ChannelWriteWouldBlock", keys, values, 1);
  }
  return ono_net_step_error("ChannelWriteFailed", reactor_value,
                            ono_net_errno("net.writeChannel", errno));
}

static OnoVal ono_net_watch_channel(OnoVal reactor_value, OnoVal channel,
                                    OnoVal active_value, OnoNetKind kind,
                                    short interest, const char *operation) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!ono_net_token_slot(reactor, channel, kind, &slot)) {
    return ono_net_step_error(
      "WatchFailed", reactor_value,
      ono_net_error("InvalidInput", operation, EINVAL,
                    "channel key is stale or belongs to another reactor"));
  }
  reactor->slots[slot].interest = ono_as_bool(active_value) ? interest : 0;
  const char *keys[1] = {"reactor"};
  OnoVal values[1] = {reactor_value};
  return ono_v_rec("Watching", keys, values, 1);
}

OnoVal ono_posix_net_watch_read_channel(OnoVal reactor, OnoVal channel,
                                        OnoVal active) {
  return ono_net_watch_channel(reactor, channel, active, ONO_NET_READ_CHANNEL,
                               POLLIN, "net.watchReadChannel");
}

OnoVal ono_posix_net_watch_write_channel(OnoVal reactor, OnoVal channel,
                                         OnoVal active) {
  return ono_net_watch_channel(reactor, channel, active, ONO_NET_WRITE_CHANNEL,
                               POLLOUT, "net.watchWriteChannel");
}

OnoVal ono_posix_net_close_read_channel(OnoVal reactor, OnoVal channel) {
  return ono_net_close_registration(reactor, channel, ONO_NET_READ_CHANNEL,
                                    "net.closeReadChannel");
}

OnoVal ono_posix_net_close_write_channel(OnoVal reactor, OnoVal channel) {
  return ono_net_close_registration(reactor, channel, ONO_NET_WRITE_CHANNEL,
                                    "net.closeWriteChannel");
}

OnoVal ono_posix_net_close(OnoVal reactor_value) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  if (!reactor) {
    return ono_v_err(ono_net_error("InvalidInput", "net.close", EINVAL,
                                   "invalid reactor"));
  }
  int first_error = 0;
  while (reactor->active_count > 0) {
    int64_t slot = reactor->active_slots[reactor->active_count - 1];
    int descriptor = reactor->slots[slot].descriptor;
    if (reactor->slots[slot].cancel_owner) {
      reactor->slots[slot].cancel_owner(reactor->slots[slot].owner);
    }
    ono_net_unregister(reactor, slot);
    if (close(descriptor) != 0 && first_error == 0) first_error = errno;
  }
  free(reactor->poll_descriptors);
  free(reactor->active_slots);
  free(reactor->slots);
  free(reactor);
  if (first_error != 0) return ono_v_err(ono_net_errno("net.close", first_error));
  return ono_v_ok(ono_v_adt0("ReactorClosed"));
}

/* ── Bounded asynchronous HTTPS client ──────────────────────────────── */

typedef void OnoCurl;
typedef struct OnoCurlList OnoCurlList;
typedef int (*OnoCurlGlobalInitFn)(long);
typedef OnoCurl *(*OnoCurlEasyInitFn)(void);
typedef void (*OnoCurlEasyCleanupFn)(OnoCurl *);
typedef int (*OnoCurlEasySetoptFn)(OnoCurl *, int, ...);
typedef int (*OnoCurlEasyPerformFn)(OnoCurl *);
typedef int (*OnoCurlEasyGetinfoFn)(OnoCurl *, int, ...);
typedef const char *(*OnoCurlEasyStrerrorFn)(int);
typedef OnoCurlList *(*OnoCurlListAppendFn)(OnoCurlList *, const char *);
typedef void (*OnoCurlListFreeAllFn)(OnoCurlList *);

typedef struct {
  void *library;
  OnoCurlGlobalInitFn global_init;
  OnoCurlEasyInitFn easy_init;
  OnoCurlEasyCleanupFn easy_cleanup;
  OnoCurlEasySetoptFn easy_setopt;
  OnoCurlEasyPerformFn easy_perform;
  OnoCurlEasyGetinfoFn easy_getinfo;
  OnoCurlEasyStrerrorFn easy_strerror;
  OnoCurlListAppendFn list_append;
  OnoCurlListFreeAllFn list_free_all;
  bool ready;
} OnoCurlProvider;

static OnoCurlProvider ono_curl;
static pthread_once_t ono_curl_once = PTHREAD_ONCE_INIT;

static bool ono_http_symbol(void *library, const char *name, void *target) {
  void *symbol = dlsym(library, name);
  if (!symbol) return false;
  memcpy(target, &symbol, sizeof symbol);
  return true;
}

static void ono_curl_initialize(void) {
  static const char *candidates[] = {
#if defined(__APPLE__)
    "/usr/lib/libcurl.4.dylib",
    "/opt/homebrew/lib/libcurl.4.dylib",
    "/usr/local/lib/libcurl.4.dylib",
    "libcurl.4.dylib", "libcurl.dylib",
#else
    "libcurl.so.4", "libcurl.so",
#endif
  };
  memset(&ono_curl, 0, sizeof ono_curl);
  for (size_t i = 0; i < sizeof candidates / sizeof candidates[0]; i++) {
    ono_curl.library = dlopen(candidates[i], RTLD_NOW | RTLD_LOCAL);
    if (ono_curl.library) break;
  }
  if (!ono_curl.library) return;
#define ONO_LOAD_CURL(field, symbol) \
  if (!ono_http_symbol(ono_curl.library, symbol, &ono_curl.field)) goto failed
  ONO_LOAD_CURL(global_init, "curl_global_init");
  ONO_LOAD_CURL(easy_init, "curl_easy_init");
  ONO_LOAD_CURL(easy_cleanup, "curl_easy_cleanup");
  ONO_LOAD_CURL(easy_setopt, "curl_easy_setopt");
  ONO_LOAD_CURL(easy_perform, "curl_easy_perform");
  ONO_LOAD_CURL(easy_getinfo, "curl_easy_getinfo");
  ONO_LOAD_CURL(easy_strerror, "curl_easy_strerror");
  ONO_LOAD_CURL(list_append, "curl_slist_append");
  ONO_LOAD_CURL(list_free_all, "curl_slist_free_all");
#undef ONO_LOAD_CURL
  if (ono_curl.global_init(3L) != 0) goto failed;
  ono_curl.ready = true;
  return;
failed:
  dlclose(ono_curl.library);
  memset(&ono_curl, 0, sizeof ono_curl);
}

typedef struct {
  unsigned char *bytes;
  size_t length;
  size_t capacity;
  size_t maximum;
  bool exceeded;
} OnoHttpBuffer;

#define ONO_HTTP_TASK_MAGIC UINT64_C(0x4f4e4f4854545031)
typedef struct {
  uint64_t magic;
  pthread_t thread;
  bool thread_started;
  volatile sig_atomic_t cancelled;
  volatile sig_atomic_t done;
  OnoNetReactor *reactor;
  int64_t slot;
  int read_descriptor;
  int write_descriptor;
  char *method;
  char *url;
  char *header_block;
  char *proxy_url;
  char *proxy_header_block;
  unsigned char *body;
  size_t body_length;
  long timeout_milliseconds;
  size_t maximum_response_bytes;
  long maximum_redirects;
  long status;
  int curl_code;
  char error[512];
  OnoHttpBuffer response_headers;
  OnoHttpBuffer response_body;
} OnoHttpTask;

enum {
  ONO_CURLOPT_WRITEDATA = 10001,
  ONO_CURLOPT_URL = 10002,
  ONO_CURLOPT_PROXY = 10004,
  ONO_CURLOPT_ERRORBUFFER = 10010,
  ONO_CURLOPT_POSTFIELDS = 10015,
  ONO_CURLOPT_USERAGENT = 10018,
  ONO_CURLOPT_HTTPHEADER = 10023,
  ONO_CURLOPT_PROXYHEADER = 10228,
  ONO_CURLOPT_HEADERDATA = 10029,
  ONO_CURLOPT_CUSTOMREQUEST = 10036,
  ONO_CURLOPT_XFERINFODATA = 10057,
  ONO_CURLOPT_ACCEPT_ENCODING = 10102,
  ONO_CURLOPT_NOPROXY = 10177,
  ONO_CURLOPT_FOLLOWLOCATION = 52,
  ONO_CURLOPT_HTTPPROXYTUNNEL = 61,
  ONO_CURLOPT_NOPROGRESS = 43,
  ONO_CURLOPT_MAXREDIRS = 68,
  ONO_CURLOPT_SSL_VERIFYPEER = 64,
  ONO_CURLOPT_SSL_VERIFYHOST = 81,
  ONO_CURLOPT_CAINFO = 10065,
  ONO_CURLOPT_NOSIGNAL = 99,
  ONO_CURLOPT_TIMEOUT_MS = 155,
  ONO_CURLOPT_CONNECTTIMEOUT_MS = 156,
  ONO_CURLOPT_WRITEFUNCTION = 20011,
  ONO_CURLOPT_HEADERFUNCTION = 20079,
  ONO_CURLOPT_XFERINFOFUNCTION = 20219,
  ONO_CURLOPT_POSTFIELDSIZE_LARGE = 30120,
  ONO_CURLINFO_RESPONSE_CODE = 0x200002,
};

static bool ono_http_buffer_append(OnoHttpBuffer *buffer,
                                   const unsigned char *bytes, size_t length) {
  if (length > buffer->maximum - buffer->length) {
    buffer->exceeded = true;
    return false;
  }
  size_t needed = buffer->length + length;
  if (needed > buffer->capacity) {
    size_t capacity = buffer->capacity == 0 ? 4096 : buffer->capacity;
    while (capacity < needed) {
      if (capacity > buffer->maximum / 2) { capacity = buffer->maximum; break; }
      capacity *= 2;
    }
    unsigned char *grown = realloc(buffer->bytes, capacity == 0 ? 1 : capacity);
    if (!grown) return false;
    buffer->bytes = grown;
    buffer->capacity = capacity;
  }
  memcpy(buffer->bytes + buffer->length, bytes, length);
  buffer->length = needed;
  return true;
}

static size_t ono_http_body_callback(char *contents, size_t size, size_t count,
                                     void *context) {
  if (size != 0 && count > SIZE_MAX / size) return 0;
  size_t length = size * count;
  return ono_http_buffer_append(context, (unsigned char *)contents, length)
    ? length : 0;
}

static int ono_http_progress_callback(void *context, long long download_total,
                                      long long download_now, long long upload_total,
                                      long long upload_now) {
  (void)download_total; (void)download_now; (void)upload_total; (void)upload_now;
  OnoHttpTask *task = context;
  return task->cancelled ? 1 : 0;
}

static OnoCurlList *ono_http_header_block(char *header_block) {
  OnoCurlList *headers = NULL;
  char *at = header_block;
  while (at && *at) {
    char *end = strchr(at, '\n');
    if (end) *end = '\0';
    if (*at) {
      OnoCurlList *next = ono_curl.list_append(headers, at);
      if (!next) {
        if (headers) ono_curl.list_free_all(headers);
        return NULL;
      }
      headers = next;
    }
    if (!end) break;
    at = end + 1;
  }
  return headers;
}

static OnoCurlList *ono_http_headers(OnoHttpTask *task) {
  return ono_http_header_block(task->header_block);
}

static void *ono_http_worker(void *context) {
  OnoHttpTask *task = context;
  OnoCurl *request = ono_curl.easy_init();
  if (!request) {
    snprintf(task->error, sizeof task->error, "cannot create native HTTPS request");
    task->curl_code = -1;
    goto complete;
  }
  OnoCurlList *headers = ono_http_headers(task);
  if (*task->header_block && !headers) {
    snprintf(task->error, sizeof task->error, "cannot allocate native HTTPS headers");
    task->curl_code = -1;
    ono_curl.easy_cleanup(request);
    goto complete;
  }
  OnoCurlList *proxy_headers = ono_http_header_block(task->proxy_header_block);
  if (*task->proxy_header_block && !proxy_headers) {
    snprintf(task->error, sizeof task->error, "cannot allocate CONNECT proxy headers");
    task->curl_code = -1;
    if (headers) ono_curl.list_free_all(headers);
    ono_curl.easy_cleanup(request);
    goto complete;
  }
  task->response_headers.maximum = 262144;
  task->response_body.maximum = task->maximum_response_bytes;
  task->error[0] = '\0';
  ono_curl.easy_setopt(request, ONO_CURLOPT_ERRORBUFFER, task->error);
  ono_curl.easy_setopt(request, ONO_CURLOPT_URL, task->url);
  ono_curl.easy_setopt(request, ONO_CURLOPT_CUSTOMREQUEST, task->method);
  ono_curl.easy_setopt(request, ONO_CURLOPT_HTTPHEADER, headers);
  if (*task->proxy_url) {
    ono_curl.easy_setopt(request, ONO_CURLOPT_PROXY, task->proxy_url);
    /* An explicitly typed proxy must not be silently bypassed by NO_PROXY. */
    ono_curl.easy_setopt(request, ONO_CURLOPT_NOPROXY, "");
    ono_curl.easy_setopt(request, ONO_CURLOPT_HTTPPROXYTUNNEL, 1L);
    ono_curl.easy_setopt(request, ONO_CURLOPT_PROXYHEADER, proxy_headers);
  }
  ono_curl.easy_setopt(
    request,
    ONO_CURLOPT_POSTFIELDS,
    task->body_length ? (const void *)task->body : (const void *)""
  );
  ono_curl.easy_setopt(request, ONO_CURLOPT_POSTFIELDSIZE_LARGE, (long long)task->body_length);
  ono_curl.easy_setopt(request, ONO_CURLOPT_TIMEOUT_MS, task->timeout_milliseconds);
  ono_curl.easy_setopt(request, ONO_CURLOPT_CONNECTTIMEOUT_MS, task->timeout_milliseconds);
  ono_curl.easy_setopt(request, ONO_CURLOPT_FOLLOWLOCATION, task->maximum_redirects > 0 ? 1L : 0L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_MAXREDIRS, task->maximum_redirects);
  ono_curl.easy_setopt(request, ONO_CURLOPT_SSL_VERIFYPEER, 1L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_SSL_VERIFYHOST, 2L);
  const char *ca_bundle = getenv("ONO_TLS_CA_BUNDLE");
  if (ca_bundle && *ca_bundle) {
    ono_curl.easy_setopt(request, ONO_CURLOPT_CAINFO, ca_bundle);
  }
  ono_curl.easy_setopt(request, ONO_CURLOPT_NOSIGNAL, 1L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_USERAGENT, "Ono/1 native-http-client");
  ono_curl.easy_setopt(request, ONO_CURLOPT_ACCEPT_ENCODING, "");
  ono_curl.easy_setopt(request, ONO_CURLOPT_WRITEFUNCTION, ono_http_body_callback);
  ono_curl.easy_setopt(request, ONO_CURLOPT_WRITEDATA, &task->response_body);
  ono_curl.easy_setopt(request, ONO_CURLOPT_HEADERFUNCTION, ono_http_body_callback);
  ono_curl.easy_setopt(request, ONO_CURLOPT_HEADERDATA, &task->response_headers);
  ono_curl.easy_setopt(request, ONO_CURLOPT_NOPROGRESS, 0L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_XFERINFOFUNCTION, ono_http_progress_callback);
  ono_curl.easy_setopt(request, ONO_CURLOPT_XFERINFODATA, task);
  task->curl_code = ono_curl.easy_perform(request);
  if (task->curl_code == 0) {
    ono_curl.easy_getinfo(request, ONO_CURLINFO_RESPONSE_CODE, &task->status);
  } else if (task->error[0] == '\0') {
    const char *message = ono_curl.easy_strerror(task->curl_code);
    snprintf(task->error, sizeof task->error, "%s", message ? message : "HTTPS request failed");
  }
  if (task->response_body.exceeded) {
    snprintf(task->error, sizeof task->error, "HTTPS response body exceeded configured bound");
  } else if (task->response_headers.exceeded) {
    snprintf(task->error, sizeof task->error, "HTTPS response headers exceeded 256 KiB");
  }
  if (headers) ono_curl.list_free_all(headers);
  if (proxy_headers) ono_curl.list_free_all(proxy_headers);
  ono_curl.easy_cleanup(request);
complete:
  task->done = 1;
  unsigned char ready = 1;
  ssize_t ignored = write(task->write_descriptor, &ready, 1);
  (void)ignored;
  close(task->write_descriptor);
  task->write_descriptor = -1;
  return NULL;
}

static void ono_http_task_free(OnoHttpTask *task) {
  if (!task) return;
  task->magic = 0;
  free(task->method); free(task->url); free(task->header_block);
  free(task->proxy_url); free(task->proxy_header_block); free(task->body);
  free(task->response_headers.bytes); free(task->response_body.bytes);
  free(task);
}

static void ono_http_task_cancel_owner(void *owner) {
  OnoHttpTask *task = owner;
  if (!task || task->magic != ONO_HTTP_TASK_MAGIC) return;
  task->cancelled = 1;
  if (task->thread_started) pthread_join(task->thread, NULL);
  if (task->write_descriptor >= 0) close(task->write_descriptor);
  ono_http_task_free(task);
}

static OnoVal ono_http_error(const char *message) {
  const char *keys[1] = {"message"};
  OnoVal values[1] = {ono_v_str(message ? message : "native HTTPS request failed",
                                (int64_t)strlen(message ? message : "native HTTPS request failed"))};
  return ono_v_rec("HttpClientError", keys, values, 1);
}

static OnoVal ono_http_step_error(const char *constructor, OnoVal reactor,
                                  const char *message) {
  const char *keys[2] = {"reactor", "error"};
  OnoVal values[2] = {reactor, ono_http_error(message)};
  return ono_v_rec(constructor, keys, values, 2);
}

static char *ono_http_copy_value(OnoVal value, size_t *length_out) {
  int64_t signed_length = ono_string_len(value);
  if (signed_length < 0) return NULL;
  size_t length = (size_t)signed_length;
  char *copy = malloc(length + 1);
  if (!copy) return NULL;
  memcpy(copy, ono_as_cstr(value), length);
  copy[length] = '\0';
  if (length_out) *length_out = length;
  return copy;
}

OnoVal ono_posix_http_client_start(OnoVal reactor_value, OnoVal request) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  if (!reactor) return ono_http_step_error("RequestStartFailed", reactor_value,
                                            "invalid reactor");
  pthread_once(&ono_curl_once, ono_curl_initialize);
  if (!ono_curl.ready) return ono_http_step_error(
    "RequestStartFailed", reactor_value, "native libcurl is unavailable");
  int64_t timeout = ono_as_int(ono_field(request, "timeoutMilliseconds"));
  int64_t maximum = ono_as_int(ono_field(request, "maximumResponseBytes"));
  int64_t redirects = ono_as_int(ono_field(request, "maximumRedirects"));
  OnoVal body_value = ono_field(request, "body");
  int64_t body_length = ono_string_len(body_value);
  if (timeout < 1 || timeout > 600000 || maximum < 1 || maximum > 67108864 ||
      redirects < 0 || redirects > 10 || body_length < 0 || body_length > 67108864) {
    return ono_http_step_error("RequestStartFailed", reactor_value,
                               "invalid native HTTPS request bounds");
  }
  OnoHttpTask *task = calloc(1, sizeof *task);
  if (!task) return ono_http_step_error("RequestStartFailed", reactor_value,
                                         "cannot allocate native HTTPS task");
  task->magic = ONO_HTTP_TASK_MAGIC;
  task->reactor = reactor;
  task->slot = -1;
  task->read_descriptor = -1;
  task->write_descriptor = -1;
  task->timeout_milliseconds = (long)timeout;
  task->maximum_response_bytes = (size_t)maximum;
  task->maximum_redirects = (long)redirects;
  task->method = ono_http_copy_value(ono_field(request, "method"), NULL);
  task->url = ono_http_copy_value(ono_field(request, "url"), NULL);
  task->header_block = ono_http_copy_value(ono_field(request, "headerBlock"), NULL);
  task->proxy_url = ono_http_copy_value(ono_field(request, "proxyUrl"), NULL);
  task->proxy_header_block = ono_http_copy_value(
    ono_field(request, "proxyHeaderBlock"), NULL);
  task->body_length = (size_t)body_length;
  task->body = malloc(task->body_length == 0 ? 1 : task->body_length);
  if (!task->method || !task->url || !task->header_block || !task->proxy_url ||
      !task->proxy_header_block || !task->body) {
    ono_http_task_free(task);
    return ono_http_step_error("RequestStartFailed", reactor_value,
                               "cannot copy native HTTPS request");
  }
  if (task->body_length) memcpy(task->body, ono_as_cstr(body_value), task->body_length);
  int descriptors[2];
  if (pipe(descriptors) != 0) {
    ono_http_task_free(task);
    return ono_http_step_error("RequestStartFailed", reactor_value,
                               "cannot create HTTPS completion descriptor");
  }
  task->read_descriptor = descriptors[0];
  task->write_descriptor = descriptors[1];
  ono_net_configure_descriptor(task->read_descriptor);
  ono_stream_set_cloexec(task->write_descriptor);
  /* The worker owns this end of the completion pipe. Cancellation can make
   * the reader disappear before a final notification, which must surface as
   * EPIPE rather than terminating the entire native Ono process. */
  ono_stream_disable_sigpipe(task->write_descriptor);
  int64_t slot = ono_net_register(reactor, task->read_descriptor,
                                  ONO_NET_BACKGROUND, POLLIN);
  if (slot < 0) {
    close(task->read_descriptor); close(task->write_descriptor);
    ono_http_task_free(task);
    return ono_http_step_error("RequestStartFailed", reactor_value,
                               "reactor capacity exhausted");
  }
  task->slot = slot;
  reactor->slots[slot].owner = task;
  reactor->slots[slot].cancel_owner = ono_http_task_cancel_owner;
  int thread_error = pthread_create(&task->thread, NULL, ono_http_worker, task);
  if (thread_error != 0) {
    reactor->slots[slot].cancel_owner = NULL;
    ono_net_unregister(reactor, slot);
    close(task->read_descriptor); close(task->write_descriptor);
    ono_http_task_free(task);
    return ono_http_step_error("RequestStartFailed", reactor_value,
                               "cannot start native HTTPS worker");
  }
  task->thread_started = true;
  OnoVal background = ono_net_token("BackgroundTask", reactor, slot);
  const char *task_keys[2] = {"background", "identity"};
  OnoVal task_values[2] = {
    background,
    ono_v_int((int64_t)(uintptr_t)task),
  };
  OnoVal task_value = ono_v_rec("Task", task_keys, task_values, 2);
  const char *keys[2] = {"reactor", "task"};
  OnoVal values[2] = {reactor_value, task_value};
  return ono_v_rec("RequestStarted", keys, values, 2);
}

static OnoHttpTask *ono_http_task(OnoVal value) {
  OnoHttpTask *task = (OnoHttpTask *)(uintptr_t)ono_as_int(ono_field(value, "identity"));
  return task && task->magic == ONO_HTTP_TASK_MAGIC ? task : NULL;
}

OnoVal ono_posix_http_client_poll(OnoVal reactor_value, OnoVal task_value,
                                  OnoVal event) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  OnoHttpTask *task = ono_http_task(task_value);
  int64_t slot = -1;
  OnoVal background = ono_field(task_value, "background");
  if (!reactor || !task || task->reactor != reactor ||
      !ono_net_token_slot(reactor, background, ONO_NET_BACKGROUND, &slot) ||
      slot != task->slot) {
    return ono_http_step_error("RequestFailed", reactor_value,
                               "invalid or stale native HTTPS task");
  }
  if (!ono_is_tag(event, "BackgroundReady") ||
      !ono_as_bool(ono_rt_eq(ono_field(event, "task"), background)) || !task->done) {
    const char *keys[2] = {"reactor", "task"};
    OnoVal values[2] = {reactor_value, task_value};
    return ono_v_rec("RequestPending", keys, values, 2);
  }
  unsigned char byte;
  ssize_t ignored = read(task->read_descriptor, &byte, 1);
  (void)ignored;
  pthread_join(task->thread, NULL);
  task->thread_started = false;
  reactor->slots[slot].cancel_owner = NULL;
  reactor->slots[slot].owner = NULL;
  ono_net_unregister(reactor, slot);
  close(task->read_descriptor);
  task->read_descriptor = -1;
  if (task->curl_code != 0 || task->error[0] != '\0') {
    char error[512];
    snprintf(error, sizeof error, "%s", task->error[0] ? task->error : "native HTTPS request failed");
    ono_http_task_free(task);
    return ono_http_step_error("RequestFailed", reactor_value, error);
  }
  const char *response_keys[3] = {"status", "headerBlock", "body"};
  OnoVal response_values[3] = {
    ono_v_int(task->status),
    ono_v_str((const char *)task->response_headers.bytes,
              (int64_t)task->response_headers.length),
    ono_v_str((const char *)task->response_body.bytes,
              (int64_t)task->response_body.length),
  };
  OnoVal response = ono_v_rec("ClientResponse", response_keys, response_values, 3);
  ono_http_task_free(task);
  const char *keys[2] = {"reactor", "response"};
  OnoVal values[2] = {reactor_value, response};
  return ono_v_rec("RequestCompleted", keys, values, 2);
}

OnoVal ono_posix_http_client_cancel(OnoVal reactor_value, OnoVal task_value) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  OnoHttpTask *task = ono_http_task(task_value);
  int64_t slot = -1;
  OnoVal background = ono_field(task_value, "background");
  if (!reactor || !task || task->reactor != reactor ||
      !ono_net_token_slot(reactor, background, ONO_NET_BACKGROUND, &slot) ||
      slot != task->slot) {
    return ono_http_step_error("RequestCancelFailed", reactor_value,
                               "invalid or stale native HTTPS task");
  }
  /* Keep the completion reader alive until the worker observes cancellation
   * and exits. Closing it first races the worker's final notification and used
   * to deliver SIGPIPE to the process on Darwin. */
  task->cancelled = 1;
  if (task->thread_started) {
    pthread_join(task->thread, NULL);
    task->thread_started = false;
  }
  reactor->slots[slot].cancel_owner = NULL;
  reactor->slots[slot].owner = NULL;
  ono_net_unregister(reactor, slot);
  close(task->read_descriptor);
  task->read_descriptor = -1;
  if (task->write_descriptor >= 0) {
    close(task->write_descriptor);
    task->write_descriptor = -1;
  }
  ono_http_task_free(task);
  const char *keys[1] = {"reactor"};
  OnoVal values[1] = {reactor_value};
  return ono_v_rec("RequestCancelled", keys, values, 1);
}

/* ── Bounded streaming HTTPS relay ────────────────────────────────────
 *
 * The accepted client descriptor is transferred from its reactor slot to a
 * native worker. libcurl pulls the declared request body directly from that
 * descriptor and each response chunk is written directly back. Only the
 * parser's initial <=64 KiB prefix and libcurl's own bounded chunks are held
 * in memory, regardless of the configured (currently <=256 MiB) transfer
 * limit. The connection is deliberately closed after one relay, which makes
 * downstream response framing unambiguous without buffering Content-Length.
 */

#define ONO_RELAY_TASK_MAGIC UINT64_C(0x4f4e4f52454c5931)
#define ONO_CURL_READFUNC_ABORT ((size_t)0x10000000)

enum {
  ONO_CURLOPT_READDATA = 10009,
  ONO_CURLOPT_UPLOAD = 46,
  ONO_CURLOPT_READFUNCTION = 20012,
  ONO_CURLOPT_INFILESIZE_LARGE = 30115,
};

typedef struct {
  uint64_t magic;
  pthread_t thread;
  bool thread_started;
  volatile sig_atomic_t cancelled;
  volatile sig_atomic_t done;
  OnoNetReactor *reactor;
  int64_t slot;
  int client_descriptor;
  int read_descriptor;
  int write_descriptor;
  char *method;
  char *url;
  char *header_block;
  unsigned char *initial_body;
  size_t initial_length;
  size_t initial_offset;
  size_t remaining_body;
  bool chunked_body;
  unsigned char chunk_input[16384];
  size_t chunk_input_offset;
  size_t chunk_input_length;
  size_t chunk_wire_bytes;
  size_t maximum_chunk_wire_bytes;
  char chunk_line[8193];
  size_t chunk_line_length;
  size_t chunk_remaining;
  size_t chunk_trailer_bytes;
  int chunk_state;
  bool expect_continue;
  long timeout_milliseconds;
  int64_t deadline_milliseconds;
  size_t maximum_request_bytes;
  size_t maximum_response_bytes;
  size_t uploaded_bytes;
  size_t downloaded_bytes;
  long status;
  int curl_code;
  bool response_headers_sent;
  char content_type[512];
  char error[512];
} OnoRelayTask;

static int64_t ono_relay_now_milliseconds(void) {
  struct timespec now;
  if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return 0;
  return (int64_t)now.tv_sec * 1000 + (int64_t)(now.tv_nsec / 1000000);
}

static bool ono_relay_wait(OnoRelayTask *task, short events) {
  while (!task->cancelled) {
    int64_t remaining = task->deadline_milliseconds - ono_relay_now_milliseconds();
    if (remaining <= 0) {
      snprintf(task->error, sizeof task->error, "HTTPS relay timed out");
      return false;
    }
    int wait = remaining > 1000 ? 1000 : (int)remaining;
    struct pollfd descriptor = {task->client_descriptor, events, 0};
    int result;
    do {
      result = poll(&descriptor, 1, wait);
    } while (result < 0 && errno == EINTR);
    if (result > 0) {
      if (descriptor.revents & (POLLERR | POLLNVAL)) {
        snprintf(task->error, sizeof task->error, "client connection failed during HTTPS relay");
        return false;
      }
      if (descriptor.revents & events) return true;
      if (descriptor.revents & POLLHUP) {
        snprintf(task->error, sizeof task->error, "client disconnected during HTTPS relay");
        return false;
      }
    } else if (result < 0) {
      snprintf(task->error, sizeof task->error, "cannot wait for client during HTTPS relay: %s",
               strerror(errno));
      return false;
    }
  }
  snprintf(task->error, sizeof task->error, "HTTPS relay was cancelled");
  return false;
}

static bool ono_relay_send_all(OnoRelayTask *task, const void *contents,
                               size_t length) {
  const unsigned char *bytes = contents;
  size_t offset = 0;
  while (offset < length && !task->cancelled) {
    ssize_t count;
#ifdef MSG_NOSIGNAL
    count = send(task->client_descriptor, bytes + offset, length - offset,
                 MSG_NOSIGNAL);
#else
    count = write(task->client_descriptor, bytes + offset, length - offset);
#endif
    if (count > 0) {
      offset += (size_t)count;
      continue;
    }
    if (count < 0 && errno == EINTR) continue;
    if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
      if (ono_relay_wait(task, POLLOUT)) continue;
      return false;
    }
    snprintf(task->error, sizeof task->error,
             "cannot write relayed response to client: %s",
             count == 0 ? "connection closed" : strerror(errno));
    return false;
  }
  return offset == length;
}

static const char *ono_relay_reason(long status) {
  switch (status) {
    case 200: return "OK";
    case 201: return "Created";
    case 204: return "No Content";
    case 400: return "Bad Request";
    case 401: return "Unauthorized";
    case 403: return "Forbidden";
    case 404: return "Not Found";
    case 405: return "Method Not Allowed";
    case 409: return "Conflict";
    case 410: return "Gone";
    case 413: return "Payload Too Large";
    case 422: return "Unprocessable Content";
    case 429: return "Too Many Requests";
    case 500: return "Internal Server Error";
    case 502: return "Bad Gateway";
    case 503: return "Service Unavailable";
    case 504: return "Gateway Timeout";
    default: return "Upstream Response";
  }
}

static bool ono_relay_send_response_head(OnoRelayTask *task) {
  if (task->response_headers_sent) return true;
  long status = task->status >= 100 && task->status <= 999 ? task->status : 502;
  const char *content_type = task->content_type[0]
    ? task->content_type : "application/octet-stream";
  char head[1400];
  int length = snprintf(
    head, sizeof head,
    "HTTP/1.1 %ld %s\r\nContent-Type: %s\r\n"
    "Cache-Control: no-cache\r\nConnection: close\r\n\r\n",
    status, ono_relay_reason(status), content_type);
  if (length < 0 || (size_t)length >= sizeof head) {
    snprintf(task->error, sizeof task->error, "upstream response headers exceed relay bound");
    return false;
  }
  if (!ono_relay_send_all(task, head, (size_t)length)) return false;
  task->response_headers_sent = true;
  return true;
}

enum {
  ONO_RELAY_CHUNK_SIZE,
  ONO_RELAY_CHUNK_DATA,
  ONO_RELAY_CHUNK_DATA_CRLF,
  ONO_RELAY_CHUNK_TRAILERS,
  ONO_RELAY_CHUNK_DONE,
};

static ssize_t ono_relay_raw_read(OnoRelayTask *task, void *destination,
                                  size_t capacity) {
  if (task->initial_offset < task->initial_length) {
    size_t available = task->initial_length - task->initial_offset;
    size_t copied = available < capacity ? available : capacity;
    memcpy(destination, task->initial_body + task->initial_offset, copied);
    task->initial_offset += copied;
    return (ssize_t)copied;
  }
  while (!task->cancelled) {
    ssize_t received = recv(task->client_descriptor, destination, capacity, 0);
    if (received >= 0) return received;
    if (errno == EINTR) continue;
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (ono_relay_wait(task, POLLIN)) continue;
      return -1;
    }
    snprintf(task->error, sizeof task->error,
             "cannot read relayed request body: %s", strerror(errno));
    return -1;
  }
  snprintf(task->error, sizeof task->error, "HTTPS relay was cancelled");
  return -1;
}

static ssize_t ono_relay_chunk_input_read(OnoRelayTask *task, void *destination,
                                          size_t capacity) {
  size_t copied = 0;
  if (task->chunk_input_offset < task->chunk_input_length) {
    size_t available = task->chunk_input_length - task->chunk_input_offset;
    copied = available < capacity ? available : capacity;
    memcpy(destination, task->chunk_input + task->chunk_input_offset, copied);
    task->chunk_input_offset += copied;
  } else {
    ssize_t received = ono_relay_raw_read(task, destination, capacity);
    if (received <= 0) return received;
    copied = (size_t)received;
  }
  if (copied > task->maximum_chunk_wire_bytes - task->chunk_wire_bytes) {
    snprintf(task->error, sizeof task->error,
             "chunked relay framing exceeded configured wire bound");
    return -1;
  }
  task->chunk_wire_bytes += copied;
  return (ssize_t)copied;
}

static bool ono_relay_chunk_next_byte(OnoRelayTask *task,
                                      unsigned char *byte) {
  if (task->chunk_input_offset == task->chunk_input_length) {
    ssize_t received = ono_relay_raw_read(task, task->chunk_input,
                                          sizeof task->chunk_input);
    if (received <= 0) {
      if (received == 0) snprintf(task->error, sizeof task->error,
        "client request body ended inside chunked framing");
      return false;
    }
    task->chunk_input_offset = 0;
    task->chunk_input_length = (size_t)received;
  }
  if (task->chunk_wire_bytes == task->maximum_chunk_wire_bytes) {
    snprintf(task->error, sizeof task->error,
             "chunked relay framing exceeded configured wire bound");
    return false;
  }
  *byte = task->chunk_input[task->chunk_input_offset++];
  task->chunk_wire_bytes++;
  return true;
}

static bool ono_relay_chunk_line(OnoRelayTask *task) {
  task->chunk_line_length = 0;
  for (;;) {
    unsigned char byte;
    if (!ono_relay_chunk_next_byte(task, &byte)) return false;
    if (task->chunk_line_length >= sizeof task->chunk_line - 1) {
      snprintf(task->error, sizeof task->error,
               "chunked relay line exceeds 8192 bytes");
      return false;
    }
    task->chunk_line[task->chunk_line_length++] = (char)byte;
    if (byte == '\n') {
      if (task->chunk_line_length < 2 ||
          task->chunk_line[task->chunk_line_length - 2] != '\r') {
        snprintf(task->error, sizeof task->error,
                 "chunked relay line is not CRLF terminated");
        return false;
      }
      task->chunk_line_length -= 2;
      task->chunk_line[task->chunk_line_length] = '\0';
      return true;
    }
  }
}

static bool ono_relay_parse_chunk_size(OnoRelayTask *task) {
  if (!ono_relay_chunk_line(task)) return false;
  size_t value = 0;
  size_t digits = 0;
  for (size_t i = 0; i < task->chunk_line_length; i++) {
    unsigned char byte = (unsigned char)task->chunk_line[i];
    if (byte == ';') break;
    unsigned digit;
    if (byte >= '0' && byte <= '9') digit = (unsigned)(byte - '0');
    else if (byte >= 'a' && byte <= 'f') digit = (unsigned)(byte - 'a') + 10;
    else if (byte >= 'A' && byte <= 'F') digit = (unsigned)(byte - 'A') + 10;
    else {
      snprintf(task->error, sizeof task->error, "invalid chunk size");
      return false;
    }
    if (value > (SIZE_MAX - digit) / 16) {
      snprintf(task->error, sizeof task->error, "chunk size overflow");
      return false;
    }
    value = value * 16 + digit;
    digits++;
  }
  if (digits == 0 || value > task->maximum_request_bytes - task->uploaded_bytes) {
    snprintf(task->error, sizeof task->error,
             digits == 0 ? "missing chunk size" :
             "chunked relay request exceeded configured payload bound");
    return false;
  }
  task->chunk_remaining = value;
  task->chunk_state = value == 0
    ? ONO_RELAY_CHUNK_TRAILERS : ONO_RELAY_CHUNK_DATA;
  return true;
}

static bool ono_relay_consume_chunk_crlf(OnoRelayTask *task) {
  unsigned char first, second;
  if (!ono_relay_chunk_next_byte(task, &first) ||
      !ono_relay_chunk_next_byte(task, &second)) return false;
  if (first != '\r' || second != '\n') {
    snprintf(task->error, sizeof task->error,
             "chunk data is not followed by CRLF");
    return false;
  }
  task->chunk_state = ONO_RELAY_CHUNK_SIZE;
  return true;
}

static bool ono_relay_consume_chunk_trailer(OnoRelayTask *task) {
  if (!ono_relay_chunk_line(task)) return false;
  if (task->chunk_line_length > 8192 - task->chunk_trailer_bytes) {
    snprintf(task->error, sizeof task->error,
             "chunked relay trailers exceed 8192 bytes");
    return false;
  }
  task->chunk_trailer_bytes += task->chunk_line_length;
  if (task->chunk_line_length == 0) {
    task->chunk_state = ONO_RELAY_CHUNK_DONE;
    return true;
  }
  bool colon = false;
  for (size_t i = 0; i < task->chunk_line_length; i++) {
    unsigned char byte = (unsigned char)task->chunk_line[i];
    if (byte == ':') colon = true;
    if ((byte < 32 && byte != '\t') || byte == 127) {
      snprintf(task->error, sizeof task->error, "invalid chunk trailer");
      return false;
    }
  }
  if (!colon) {
    snprintf(task->error, sizeof task->error, "invalid chunk trailer");
    return false;
  }
  return true;
}

static size_t ono_relay_read_chunked(char *destination, size_t capacity,
                                     OnoRelayTask *task) {
  for (;;) {
    switch (task->chunk_state) {
      case ONO_RELAY_CHUNK_SIZE:
        if (!ono_relay_parse_chunk_size(task)) return ONO_CURL_READFUNC_ABORT;
        break;
      case ONO_RELAY_CHUNK_DATA: {
        size_t wanted = task->chunk_remaining < capacity
          ? task->chunk_remaining : capacity;
        ssize_t received = ono_relay_chunk_input_read(task, destination, wanted);
        if (received <= 0) {
          if (received == 0) snprintf(task->error, sizeof task->error,
            "client request body ended inside chunk data");
          return ONO_CURL_READFUNC_ABORT;
        }
        task->chunk_remaining -= (size_t)received;
        task->uploaded_bytes += (size_t)received;
        if (task->chunk_remaining == 0)
          task->chunk_state = ONO_RELAY_CHUNK_DATA_CRLF;
        return (size_t)received;
      }
      case ONO_RELAY_CHUNK_DATA_CRLF:
        if (!ono_relay_consume_chunk_crlf(task)) return ONO_CURL_READFUNC_ABORT;
        break;
      case ONO_RELAY_CHUNK_TRAILERS:
        if (!ono_relay_consume_chunk_trailer(task)) return ONO_CURL_READFUNC_ABORT;
        break;
      case ONO_RELAY_CHUNK_DONE:
        return 0;
      default:
        snprintf(task->error, sizeof task->error, "invalid chunk decoder state");
        return ONO_CURL_READFUNC_ABORT;
    }
  }
}

static size_t ono_relay_read_callback(char *destination, size_t size,
                                      size_t count, void *context) {
  OnoRelayTask *task = context;
  if (size != 0 && count > SIZE_MAX / size) return ONO_CURL_READFUNC_ABORT;
  size_t capacity = size * count;
  if (capacity == 0) return 0;
  if (task->cancelled) return ONO_CURL_READFUNC_ABORT;
  if (task->chunked_body)
    return ono_relay_read_chunked(destination, capacity, task);
  bool from_initial = task->initial_offset < task->initial_length;
  if (!from_initial && task->remaining_body == 0) return 0;
  size_t available = from_initial
    ? task->initial_length - task->initial_offset : task->remaining_body;
  size_t wanted = available < capacity ? available : capacity;
  ssize_t received = ono_relay_raw_read(task, destination, wanted);
  if (received <= 0) {
    if (received == 0) snprintf(task->error, sizeof task->error,
      "client request body ended before Content-Length");
    return ONO_CURL_READFUNC_ABORT;
  }
  if (!from_initial) task->remaining_body -= (size_t)received;
  task->uploaded_bytes += (size_t)received;
  return (size_t)received;
}

static size_t ono_relay_header_callback(char *contents, size_t size,
                                        size_t count, void *context) {
  OnoRelayTask *task = context;
  if (size != 0 && count > SIZE_MAX / size) return 0;
  size_t length = size * count;
  if (length >= 5 && memcmp(contents, "HTTP/", 5) == 0) {
    const char *space = memchr(contents, ' ', length);
    if (space) task->status = strtol(space + 1, NULL, 10);
    task->content_type[0] = '\0';
    return length;
  }
  static const char content_type_name[] = "content-type:";
  if (length > sizeof content_type_name - 1 &&
      strncasecmp(contents, content_type_name, sizeof content_type_name - 1) == 0) {
    const char *value = contents + sizeof content_type_name - 1;
    const char *end = contents + length;
    while (value < end && (*value == ' ' || *value == '\t')) value++;
    while (end > value && (end[-1] == '\r' || end[-1] == '\n' ||
                           end[-1] == ' ' || end[-1] == '\t')) end--;
    size_t value_length = (size_t)(end - value);
    if (value_length > 0 && value_length < sizeof task->content_type) {
      bool valid = true;
      for (size_t i = 0; i < value_length; i++) {
        unsigned char byte = (unsigned char)value[i];
        if ((byte < 32 && byte != 9) || byte == 127) { valid = false; break; }
      }
      if (valid) {
        memcpy(task->content_type, value, value_length);
        task->content_type[value_length] = '\0';
      }
    }
  }
  if ((length == 2 && contents[0] == '\r' && contents[1] == '\n') ||
      (length == 1 && contents[0] == '\n')) {
    if (task->status >= 100 && task->status < 200) {
      task->content_type[0] = '\0';
      return length;
    }
    if (!ono_relay_send_response_head(task)) return 0;
  }
  return length;
}

static size_t ono_relay_write_callback(char *contents, size_t size,
                                       size_t count, void *context) {
  OnoRelayTask *task = context;
  if (size != 0 && count > SIZE_MAX / size) return 0;
  size_t length = size * count;
  if (length > task->maximum_response_bytes - task->downloaded_bytes) {
    snprintf(task->error, sizeof task->error,
             "HTTPS relay response exceeded configured bound");
    return 0;
  }
  if (!ono_relay_send_response_head(task)) return 0;
  if (!ono_relay_send_all(task, contents, length)) return 0;
  task->downloaded_bytes += length;
  return length;
}

static int ono_relay_progress_callback(void *context, long long download_total,
                                       long long download_now, long long upload_total,
                                       long long upload_now) {
  (void)download_total; (void)download_now; (void)upload_total; (void)upload_now;
  OnoRelayTask *task = context;
  if (task->cancelled) return 1;
  if (ono_relay_now_milliseconds() >= task->deadline_milliseconds) {
    snprintf(task->error, sizeof task->error, "HTTPS relay timed out");
    return 1;
  }
  return 0;
}

static OnoCurlList *ono_relay_headers(char *header_block) {
  OnoCurlList *headers = NULL;
  char *at = header_block;
  while (at && *at) {
    char *end = strchr(at, '\n');
    if (end) *end = '\0';
    if (*at) {
      OnoCurlList *next = ono_curl.list_append(headers, at);
      if (!next) {
        if (headers) ono_curl.list_free_all(headers);
        return NULL;
      }
      headers = next;
    }
    if (!end) break;
    at = end + 1;
  }
  return headers;
}

static void ono_relay_best_effort_error(OnoRelayTask *task) {
  if (task->response_headers_sent || task->cancelled) return;
  static const char body[] = "upstream Git relay failed\n";
  char response[512];
  int length = snprintf(
    response, sizeof response,
    "HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain; charset=utf-8\r\n"
    "Cache-Control: no-cache\r\nConnection: close\r\nContent-Length: %zu\r\n\r\n%s",
    sizeof body - 1, body);
  if (length > 0 && (size_t)length < sizeof response) {
    (void)ono_relay_send_all(task, response, (size_t)length);
  }
}

static void *ono_relay_worker(void *context) {
  OnoRelayTask *task = context;
  task->deadline_milliseconds = ono_relay_now_milliseconds() +
    task->timeout_milliseconds;
  if (task->expect_continue) {
    static const char continued[] = "HTTP/1.1 100 Continue\r\n\r\n";
    if (!ono_relay_send_all(task, continued, sizeof continued - 1)) goto complete;
  }
  OnoCurl *request = ono_curl.easy_init();
  if (!request) {
    snprintf(task->error, sizeof task->error, "cannot create native HTTPS relay");
    task->curl_code = -1;
    goto complete;
  }
  OnoCurlList *headers = ono_relay_headers(task->header_block);
  if (*task->header_block && !headers) {
    snprintf(task->error, sizeof task->error, "cannot allocate HTTPS relay headers");
    task->curl_code = -1;
    ono_curl.easy_cleanup(request);
    goto complete;
  }
  task->error[0] = '\0';
  ono_curl.easy_setopt(request, ONO_CURLOPT_ERRORBUFFER, task->error);
  ono_curl.easy_setopt(request, ONO_CURLOPT_URL, task->url);
  ono_curl.easy_setopt(request, ONO_CURLOPT_CUSTOMREQUEST, task->method);
  ono_curl.easy_setopt(request, ONO_CURLOPT_HTTPHEADER, headers);
  ono_curl.easy_setopt(request, ONO_CURLOPT_TIMEOUT_MS, task->timeout_milliseconds);
  ono_curl.easy_setopt(request, ONO_CURLOPT_CONNECTTIMEOUT_MS, task->timeout_milliseconds);
  ono_curl.easy_setopt(request, ONO_CURLOPT_FOLLOWLOCATION, 0L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_MAXREDIRS, 0L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_SSL_VERIFYPEER, 1L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_SSL_VERIFYHOST, 2L);
  const char *ca_bundle = getenv("ONO_TLS_CA_BUNDLE");
  if (ca_bundle && *ca_bundle) ono_curl.easy_setopt(request, ONO_CURLOPT_CAINFO, ca_bundle);
  ono_curl.easy_setopt(request, ONO_CURLOPT_NOSIGNAL, 1L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_USERAGENT, "Ono/1 native-http-relay");
  ono_curl.easy_setopt(request, ONO_CURLOPT_WRITEFUNCTION, ono_relay_write_callback);
  ono_curl.easy_setopt(request, ONO_CURLOPT_WRITEDATA, task);
  ono_curl.easy_setopt(request, ONO_CURLOPT_HEADERFUNCTION, ono_relay_header_callback);
  ono_curl.easy_setopt(request, ONO_CURLOPT_HEADERDATA, task);
  ono_curl.easy_setopt(request, ONO_CURLOPT_NOPROGRESS, 0L);
  ono_curl.easy_setopt(request, ONO_CURLOPT_XFERINFOFUNCTION, ono_relay_progress_callback);
  ono_curl.easy_setopt(request, ONO_CURLOPT_XFERINFODATA, task);
  size_t total_body = task->initial_length + task->remaining_body;
  if (strcmp(task->method, "POST") == 0) {
    ono_curl.easy_setopt(request, ONO_CURLOPT_UPLOAD, 1L);
    ono_curl.easy_setopt(request, ONO_CURLOPT_READFUNCTION, ono_relay_read_callback);
    ono_curl.easy_setopt(request, ONO_CURLOPT_READDATA, task);
    if (!task->chunked_body)
      ono_curl.easy_setopt(request, ONO_CURLOPT_INFILESIZE_LARGE, (long long)total_body);
  }
  task->curl_code = ono_curl.easy_perform(request);
  if (task->curl_code == 0) {
    ono_curl.easy_getinfo(request, ONO_CURLINFO_RESPONSE_CODE, &task->status);
    if (!task->response_headers_sent) (void)ono_relay_send_response_head(task);
  } else if (task->error[0] == '\0') {
    const char *message = ono_curl.easy_strerror(task->curl_code);
    snprintf(task->error, sizeof task->error, "%s",
             message ? message : "HTTPS relay failed");
  }
  if (headers) ono_curl.list_free_all(headers);
  ono_curl.easy_cleanup(request);
complete:
  if (task->error[0] != '\0' || task->curl_code != 0) {
    ono_relay_best_effort_error(task);
  }
  if (task->client_descriptor >= 0) {
    close(task->client_descriptor);
    task->client_descriptor = -1;
  }
  task->done = 1;
  unsigned char ready = 1;
  ssize_t ignored = write(task->write_descriptor, &ready, 1);
  (void)ignored;
  close(task->write_descriptor);
  task->write_descriptor = -1;
  return NULL;
}

static void ono_relay_task_free(OnoRelayTask *task) {
  if (!task) return;
  task->magic = 0;
  free(task->method);
  free(task->url);
  free(task->header_block);
  free(task->initial_body);
  free(task);
}

static void ono_relay_task_cancel_owner(void *owner) {
  OnoRelayTask *task = owner;
  if (!task || task->magic != ONO_RELAY_TASK_MAGIC) return;
  task->cancelled = 1;
  if (task->thread_started) pthread_join(task->thread, NULL);
  if (task->client_descriptor >= 0) close(task->client_descriptor);
  if (task->write_descriptor >= 0) close(task->write_descriptor);
  ono_relay_task_free(task);
}

static OnoVal ono_relay_error(const char *message) {
  const char *keys[1] = {"message"};
  const char *text = message ? message : "native HTTPS relay failed";
  OnoVal values[1] = {ono_v_str(text, (int64_t)strlen(text))};
  return ono_v_rec("RelayError", keys, values, 1);
}

static OnoVal ono_relay_step_error(const char *constructor, OnoVal reactor,
                                   const char *message) {
  const char *keys[2] = {"reactor", "error"};
  OnoVal values[2] = {reactor, ono_relay_error(message)};
  return ono_v_rec(constructor, keys, values, 2);
}

OnoVal ono_posix_http_relay_start(OnoVal reactor_value, OnoVal connection,
                                  OnoVal request) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  int64_t slot = -1;
  if (!reactor || !ono_net_token_slot(reactor, connection, ONO_NET_CONNECTION, &slot)) {
    return ono_relay_step_error("RelayRawStartFailed", reactor_value,
                                "invalid or stale relay connection");
  }
  pthread_once(&ono_curl_once, ono_curl_initialize);
  if (!ono_curl.ready) return ono_relay_step_error(
    "RelayRawStartFailed", reactor_value, "native libcurl is unavailable");
  int64_t remaining = ono_as_int(ono_field(request, "remainingBodyBytes"));
  int64_t timeout = ono_as_int(ono_field(request, "timeoutMilliseconds"));
  int64_t maximum_request = ono_as_int(ono_field(request, "maximumRequestBytes"));
  int64_t maximum_response = ono_as_int(ono_field(request, "maximumResponseBytes"));
  bool chunked_body = ono_as_bool(ono_field(request, "chunkedBody"));
  OnoVal initial_value = ono_field(request, "initialBody");
  int64_t initial_length = ono_string_len(initial_value);
  if (remaining < 0 || timeout < 1 || timeout > 300000 ||
      maximum_request < 1 || maximum_request > 268435456 ||
      maximum_response < 1 || maximum_response > 268435456 ||
      initial_length < 0 || initial_length > maximum_request ||
      remaining > maximum_request - initial_length) {
    return ono_relay_step_error("RelayRawStartFailed", reactor_value,
                                "invalid native HTTPS relay bounds");
  }
  OnoRelayTask *task = calloc(1, sizeof *task);
  if (!task) return ono_relay_step_error(
    "RelayRawStartFailed", reactor_value, "cannot allocate native HTTPS relay");
  task->magic = ONO_RELAY_TASK_MAGIC;
  task->reactor = reactor;
  task->slot = slot;
  task->client_descriptor = reactor->slots[slot].descriptor;
  task->read_descriptor = -1;
  task->write_descriptor = -1;
  task->remaining_body = (size_t)remaining;
  task->chunked_body = chunked_body;
  task->maximum_chunk_wire_bytes = (size_t)maximum_request +
    (size_t)maximum_request / 2 + 8192;
  task->chunk_state = ONO_RELAY_CHUNK_SIZE;
  task->expect_continue = ono_as_bool(ono_field(request, "expectContinue"));
  task->timeout_milliseconds = (long)timeout;
  task->maximum_request_bytes = (size_t)maximum_request;
  task->maximum_response_bytes = (size_t)maximum_response;
  task->method = ono_http_copy_value(ono_field(request, "method"), NULL);
  task->url = ono_http_copy_value(ono_field(request, "url"), NULL);
  task->header_block = ono_http_copy_value(ono_field(request, "headerBlock"), NULL);
  task->initial_length = (size_t)initial_length;
  task->initial_body = malloc(task->initial_length == 0 ? 1 : task->initial_length);
  if (!task->method || !task->url || !task->header_block || !task->initial_body ||
      (strcmp(task->method, "GET") != 0 && strcmp(task->method, "POST") != 0) ||
      (strcmp(task->method, "GET") == 0 &&
       (task->initial_length != 0 || task->remaining_body != 0 ||
        task->chunked_body))) {
    task->client_descriptor = -1;
    ono_relay_task_free(task);
    return ono_relay_step_error("RelayRawStartFailed", reactor_value,
                                "invalid native HTTPS relay request");
  }
  if (task->initial_length) {
    memcpy(task->initial_body, ono_as_cstr(initial_value), task->initial_length);
  }
  int descriptors[2];
  if (pipe(descriptors) != 0) {
    task->client_descriptor = -1;
    ono_relay_task_free(task);
    return ono_relay_step_error("RelayRawStartFailed", reactor_value,
                                "cannot create HTTPS relay completion descriptor");
  }
  task->read_descriptor = descriptors[0];
  task->write_descriptor = descriptors[1];
  ono_net_configure_descriptor(task->read_descriptor);
  ono_stream_set_cloexec(task->write_descriptor);
  ono_stream_disable_sigpipe(task->write_descriptor);
  reactor->slots[slot].descriptor = task->read_descriptor;
  reactor->slots[slot].kind = ONO_NET_BACKGROUND;
  reactor->slots[slot].interest = POLLIN;
  reactor->slots[slot].owner = task;
  reactor->slots[slot].cancel_owner = ono_relay_task_cancel_owner;
  int thread_error = pthread_create(&task->thread, NULL, ono_relay_worker, task);
  if (thread_error != 0) {
    reactor->slots[slot].descriptor = task->client_descriptor;
    reactor->slots[slot].kind = ONO_NET_CONNECTION;
    reactor->slots[slot].interest = 0;
    reactor->slots[slot].owner = NULL;
    reactor->slots[slot].cancel_owner = NULL;
    close(task->read_descriptor);
    close(task->write_descriptor);
    task->read_descriptor = -1;
    task->write_descriptor = -1;
    task->client_descriptor = -1;
    ono_relay_task_free(task);
    return ono_relay_step_error("RelayRawStartFailed", reactor_value,
                                "cannot start native HTTPS relay worker");
  }
  task->thread_started = true;
  OnoVal background = ono_net_token("BackgroundTask", reactor, slot);
  const char *task_keys[2] = {"background", "identity"};
  OnoVal task_values[2] = {
    background,
    ono_v_int((int64_t)(uintptr_t)task),
  };
  OnoVal task_value = ono_v_rec("RelayTask", task_keys, task_values, 2);
  const char *keys[2] = {"reactor", "task"};
  OnoVal values[2] = {reactor_value, task_value};
  return ono_v_rec("RelayRawStarted", keys, values, 2);
}

static OnoRelayTask *ono_relay_task(OnoVal value) {
  OnoRelayTask *task = (OnoRelayTask *)(uintptr_t)ono_as_int(ono_field(value, "identity"));
  return task && task->magic == ONO_RELAY_TASK_MAGIC ? task : NULL;
}

OnoVal ono_posix_http_relay_poll(OnoVal reactor_value, OnoVal task_value,
                                 OnoVal event) {
  OnoNetReactor *reactor = ono_net_reactor(reactor_value);
  OnoRelayTask *task = ono_relay_task(task_value);
  int64_t slot = -1;
  OnoVal background = ono_field(task_value, "background");
  if (!reactor || !task || task->reactor != reactor ||
      !ono_net_token_slot(reactor, background, ONO_NET_BACKGROUND, &slot) ||
      slot != task->slot) {
    return ono_relay_step_error("RelayRawFailed", reactor_value,
                                "invalid or stale native HTTPS relay");
  }
  if (!ono_is_tag(event, "BackgroundReady") ||
      !ono_as_bool(ono_rt_eq(ono_field(event, "task"), background)) || !task->done) {
    const char *keys[1] = {"reactor"};
    OnoVal values[1] = {reactor_value};
    return ono_v_rec("RelayRawPending", keys, values, 1);
  }
  unsigned char byte;
  ssize_t ignored = read(task->read_descriptor, &byte, 1);
  (void)ignored;
  pthread_join(task->thread, NULL);
  task->thread_started = false;
  reactor->slots[slot].cancel_owner = NULL;
  reactor->slots[slot].owner = NULL;
  ono_net_unregister(reactor, slot);
  close(task->read_descriptor);
  task->read_descriptor = -1;
  bool failed = task->curl_code != 0 || task->error[0] != '\0';
  long status = task->status;
  size_t uploaded = task->uploaded_bytes;
  size_t downloaded = task->downloaded_bytes;
  char error[512];
  snprintf(error, sizeof error, "%s",
           task->error[0] ? task->error : "native HTTPS relay failed");
  ono_relay_task_free(task);
  if (failed) return ono_relay_step_error("RelayRawFailed", reactor_value, error);
  const char *keys[4] = {"reactor", "status", "uploadedBytes", "downloadedBytes"};
  OnoVal values[4] = {
    reactor_value,
    ono_v_int(status),
    ono_v_int((int64_t)uploaded),
    ono_v_int((int64_t)downloaded),
  };
  return ono_v_rec("RelayRawCompleted", keys, values, 4);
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

static OnoVal ono_fs_read_bounded_descriptor(int descriptor, OnoVal subject,
                                              int64_t maximum, bool require_utf8,
                                              const char *operation) {
  struct stat status;
  if (fstat(descriptor, &status) != 0) {
    int error_code = errno; close(descriptor);
    return ono_system_errno_result(operation, subject, error_code);
  }
  if (!S_ISREG(status.st_mode)) {
    close(descriptor);
    return ono_v_err(ono_system_error_value("Unsupported", operation, subject,
                                           0, "bounded whole-file reads require a regular file"));
  }
  if (status.st_size < 0 || status.st_size > maximum) {
    close(descriptor);
    return ono_system_limit_result(operation, subject, "file exceeds maximumBytes");
  }
  size_t capacity = (size_t)maximum + 1;
  char *buffer = malloc(capacity == 0 ? 1 : capacity);
  if (!buffer) {
    close(descriptor);
    return ono_system_limit_result(operation, subject, "out of memory reading file");
  }
  size_t length = 0;
  while (length < capacity) {
    ssize_t count = read(descriptor, buffer + length, capacity - length);
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) {
      int error_code = errno; free(buffer); close(descriptor);
      return ono_system_errno_result(operation, subject, error_code);
    }
    if (count == 0) break;
    length += (size_t)count;
  }
  close(descriptor);
  if (length > (size_t)maximum) {
    free(buffer);
    return ono_system_limit_result(operation, subject, "file grew beyond maximumBytes while reading");
  }
  if (require_utf8 && !ono_valid_utf8((const unsigned char *)buffer, length)) {
    free(buffer);
    return ono_v_err(ono_system_error_value("InvalidData", operation, subject,
                                           EILSEQ, "file is not valid UTF-8"));
  }
  OnoVal result = ono_v_str(buffer, (int64_t)length);
  free(buffer);
  return ono_v_ok(result);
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
  int descriptor = open(ono_as_cstr(path_string), O_RDONLY | O_CLOEXEC);
  if (descriptor < 0) return ono_system_errno_result(operation, path_string, errno);
  return ono_fs_read_bounded_descriptor(descriptor, path_string, maximum,
                                        require_utf8, operation);
}

OnoVal ono_posix_fs_read_bytes_bounded(OnoVal path, OnoVal maximum_bytes) {
  return ono_fs_read_bounded(path, maximum_bytes, false);
}

OnoVal ono_posix_fs_read_bytes_beneath(OnoVal root, OnoVal relative,
                                       OnoVal maximum_bytes) {
  const char *operation = "fs.readBytesBeneath";
  OnoVal root_string = ono_path_string(root);
  OnoVal relative_string = ono_path_string(relative);
  const char *relative_path = ono_as_cstr(relative_string);
  int64_t maximum = ono_as_int(maximum_bytes);
  if (maximum < 0 || maximum > 64 * 1024 * 1024) {
    return ono_v_err(ono_system_error_value("InvalidInput", operation, relative_string,
                                           EINVAL,
                                           "maximumBytes must be between 0 and 67108864"));
  }
  size_t relative_length = strlen(relative_path);
  if (relative_length == 0 || relative_path[0] == '/' ||
      relative_path[relative_length - 1] == '/') {
    return ono_v_err(ono_system_error_value("InvalidInput", operation, relative_string,
                                           EINVAL,
                                           "relative path must be non-empty and relative"));
  }

  int descriptor = open(ono_as_cstr(root_string),
                        O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (descriptor < 0) return ono_system_errno_result(operation, root_string, errno);

  char *path_copy = malloc(relative_length + 1);
  if (!path_copy) {
    close(descriptor);
    return ono_system_limit_result(operation, relative_string,
                                   "out of memory traversing relative path");
  }
  memcpy(path_copy, relative_path, relative_length + 1);
  char *segment = path_copy;
  for (;;) {
    char *separator = strchr(segment, '/');
    bool final = separator == NULL;
    if (separator) *separator = '\0';
    if (segment[0] == '\0' || strcmp(segment, ".") == 0 ||
        strcmp(segment, "..") == 0) {
      free(path_copy);
      close(descriptor);
      return ono_v_err(ono_system_error_value("InvalidInput", operation,
                                             relative_string, EINVAL,
                                             "relative path contains an invalid component"));
    }
    int flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW;
    if (!final) flags |= O_DIRECTORY;
    int next_descriptor = openat(descriptor, segment, flags);
    if (next_descriptor < 0) {
      int error_code = errno;
      free(path_copy);
      close(descriptor);
      return ono_system_errno_result(operation, relative_string, error_code);
    }
    close(descriptor);
    descriptor = next_descriptor;
    if (final) break;
    segment = separator + 1;
  }
  free(path_copy);
  return ono_fs_read_bounded_descriptor(descriptor, relative_string, maximum,
                                        false, operation);
}

OnoVal ono_posix_fs_read_bytes_range_beneath(OnoVal root, OnoVal relative,
                                             OnoVal offset_value,
                                             OnoVal maximum_bytes) {
  const char *operation = "fs.readBytesRangeBeneath";
  OnoVal root_string = ono_path_string(root);
  OnoVal relative_string = ono_path_string(relative);
  const char *relative_path = ono_as_cstr(relative_string);
  int64_t offset = ono_as_int(offset_value);
  int64_t maximum = ono_as_int(maximum_bytes);
  if (offset < 0) {
    return ono_v_err(ono_system_error_value("InvalidInput", operation,
                                           relative_string, EINVAL,
                                           "offset must not be negative"));
  }
  if (maximum < 0 || maximum > 64 * 1024 * 1024) {
    return ono_v_err(ono_system_error_value("InvalidInput", operation,
                                           relative_string, EINVAL,
                                           "maximumBytes must be between 0 and 67108864"));
  }
  off_t host_offset = (off_t)offset;
  if ((int64_t)host_offset != offset) {
    return ono_system_limit_result(operation, relative_string,
                                   "offset is not representable by the host filesystem");
  }
  size_t relative_length = strlen(relative_path);
  if (relative_length == 0 || relative_path[0] == '/' ||
      relative_path[relative_length - 1] == '/') {
    return ono_v_err(ono_system_error_value("InvalidInput", operation,
                                           relative_string, EINVAL,
                                           "relative path must be non-empty and relative"));
  }

  int descriptor = open(ono_as_cstr(root_string),
                        O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (descriptor < 0) return ono_system_errno_result(operation, root_string, errno);
  char *path_copy = malloc(relative_length + 1);
  if (!path_copy) {
    close(descriptor);
    return ono_system_limit_result(operation, relative_string,
                                   "out of memory traversing relative path");
  }
  memcpy(path_copy, relative_path, relative_length + 1);
  char *segment = path_copy;
  for (;;) {
    char *separator = strchr(segment, '/');
    bool final = separator == NULL;
    if (separator) *separator = '\0';
    if (segment[0] == '\0' || strcmp(segment, ".") == 0 ||
        strcmp(segment, "..") == 0) {
      free(path_copy);
      close(descriptor);
      return ono_v_err(ono_system_error_value(
        "InvalidInput", operation, relative_string, EINVAL,
        "relative path contains an invalid component"));
    }
    int flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW;
    if (!final) flags |= O_DIRECTORY;
    int next_descriptor = openat(descriptor, segment, flags);
    if (next_descriptor < 0) {
      int error_code = errno;
      free(path_copy);
      close(descriptor);
      return ono_system_errno_result(operation, relative_string, error_code);
    }
    close(descriptor);
    descriptor = next_descriptor;
    if (final) break;
    segment = separator + 1;
  }
  free(path_copy);

  struct stat status;
  if (fstat(descriptor, &status) != 0) {
    int error_code = errno;
    close(descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  if (!S_ISREG(status.st_mode)) {
    close(descriptor);
    return ono_v_err(ono_system_error_value(
      "Unsupported", operation, relative_string, 0,
      "bounded range reads require a regular file"));
  }
  size_t capacity = (size_t)maximum;
  char *buffer = malloc(capacity == 0 ? 1 : capacity);
  if (!buffer) {
    close(descriptor);
    return ono_system_limit_result(operation, relative_string,
                                   "out of memory reading file range");
  }
  size_t length = 0;
  while (length < capacity) {
    if (length > (size_t)INT64_MAX - (size_t)offset) {
      free(buffer);
      close(descriptor);
      return ono_system_limit_result(operation, relative_string,
                                     "file range offset overflow");
    }
    ssize_t count = pread(descriptor, buffer + length, capacity - length,
                          host_offset + (off_t)length);
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) {
      int error_code = errno;
      free(buffer);
      close(descriptor);
      return ono_system_errno_result(operation, relative_string, error_code);
    }
    if (count == 0) break;
    length += (size_t)count;
  }
  close(descriptor);
  OnoVal result = ono_v_str(buffer, (int64_t)length);
  free(buffer);
  return ono_v_ok(result);
}

static _Atomic uint64_t ono_fs_atomic_write_sequence = 1;

static bool ono_fs_direct_child(const char *name) {
  if (!name || !*name || strlen(name) > 255 || strchr(name, '/')) return false;
  return strcmp(name, ".") != 0 && strcmp(name, "..") != 0;
}

OnoVal ono_posix_fs_create_directory_beneath(OnoVal root, OnoVal relative) {
  const char *operation = "fs.createDirectoryBeneath";
  OnoVal root_string = ono_path_string(root);
  OnoVal relative_string = ono_path_string(relative);
  const char *name = ono_as_cstr(relative_string);
  if (!ono_fs_direct_child(name)) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", operation, relative_string, EINVAL,
      "directory name must be one non-dot relative component"));
  }
  int root_descriptor = open(ono_as_cstr(root_string),
                             O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (root_descriptor < 0)
    return ono_system_errno_result(operation, root_string, errno);
  if (mkdirat(root_descriptor, name, 0700) != 0) {
    int error_code = errno;
    close(root_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  if (fsync(root_descriptor) != 0) {
    int error_code = errno;
    (void)unlinkat(root_descriptor, name, AT_REMOVEDIR);
    close(root_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  close(root_descriptor);
  return ono_v_ok(ono_v_adt0("Written"));
}

OnoVal ono_posix_fs_remove_empty_directory_beneath(OnoVal root,
                                                    OnoVal relative) {
  const char *operation = "fs.removeEmptyDirectoryBeneath";
  OnoVal root_string = ono_path_string(root);
  OnoVal relative_string = ono_path_string(relative);
  const char *name = ono_as_cstr(relative_string);
  if (!ono_fs_direct_child(name)) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", operation, relative_string, EINVAL,
      "directory name must be one non-dot relative component"));
  }
  int root_descriptor = open(ono_as_cstr(root_string),
                             O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (root_descriptor < 0)
    return ono_system_errno_result(operation, root_string, errno);
  struct stat status;
  if (fstatat(root_descriptor, name, &status, AT_SYMLINK_NOFOLLOW) != 0) {
    int error_code = errno;
    close(root_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  if (!S_ISDIR(status.st_mode)) {
    close(root_descriptor);
    return ono_v_err(ono_system_error_value(
      "Unsupported", operation, relative_string, 0,
      "target exists and is not a directory"));
  }
  if (unlinkat(root_descriptor, name, AT_REMOVEDIR) != 0) {
    int error_code = errno;
    close(root_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  if (fsync(root_descriptor) != 0) {
    int error_code = errno;
    close(root_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  close(root_descriptor);
  return ono_v_ok(ono_v_adt0("Written"));
}

OnoVal ono_posix_fs_write_bytes_beneath(OnoVal root, OnoVal relative,
                                        OnoVal contents) {
  const char *operation = "fs.writeBytesBeneath";
  OnoVal root_string = ono_path_string(root);
  OnoVal relative_string = ono_path_string(relative);
  const char *relative_path = ono_as_cstr(relative_string);
  int64_t contents_length_value = ono_string_len(contents);
  if (contents_length_value < 0 || contents_length_value > 64 * 1024 * 1024) {
    return ono_system_limit_result(operation, relative_string,
                                   "contents exceed the 67108864 byte limit");
  }
  size_t relative_length = strlen(relative_path);
  if (relative_length == 0 || relative_path[0] == '/' ||
      relative_path[relative_length - 1] == '/') {
    return ono_v_err(ono_system_error_value("InvalidInput", operation,
                                           relative_string, EINVAL,
                                           "relative path must be non-empty and relative"));
  }

  int parent_descriptor = open(ono_as_cstr(root_string),
                               O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (parent_descriptor < 0) {
    return ono_system_errno_result(operation, root_string, errno);
  }

  char *path_copy = malloc(relative_length + 1);
  if (!path_copy) {
    close(parent_descriptor);
    return ono_system_limit_result(operation, relative_string,
                                   "out of memory traversing relative path");
  }
  memcpy(path_copy, relative_path, relative_length + 1);
  char *segment = path_copy;
  char *final_name = NULL;
  for (;;) {
    char *separator = strchr(segment, '/');
    bool final = separator == NULL;
    if (separator) *separator = '\0';
    if (segment[0] == '\0' || strcmp(segment, ".") == 0 ||
        strcmp(segment, "..") == 0) {
      free(path_copy);
      close(parent_descriptor);
      return ono_v_err(ono_system_error_value(
        "InvalidInput", operation, relative_string, EINVAL,
        "relative path contains an invalid component"));
    }
    if (final) {
      final_name = segment;
      break;
    }
    int next_descriptor = openat(parent_descriptor, segment,
                                 O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (next_descriptor < 0) {
      int error_code = errno;
      free(path_copy);
      close(parent_descriptor);
      return ono_system_errno_result(operation, relative_string, error_code);
    }
    close(parent_descriptor);
    parent_descriptor = next_descriptor;
    segment = separator + 1;
  }

  struct stat destination_status;
  bool destination_exists = false;
  if (fstatat(parent_descriptor, final_name, &destination_status,
              AT_SYMLINK_NOFOLLOW) == 0) {
    destination_exists = true;
    if (!S_ISREG(destination_status.st_mode)) {
      free(path_copy);
      close(parent_descriptor);
      return ono_v_err(ono_system_error_value(
        "Unsupported", operation, relative_string, 0,
        "destination exists and is not a regular file"));
    }
  } else if (errno != ENOENT) {
    int error_code = errno;
    free(path_copy);
    close(parent_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }

  char temporary_name[96];
  int temporary_descriptor = -1;
  for (unsigned int attempt = 0; attempt < 128; attempt++) {
    uint64_t sequence = atomic_fetch_add_explicit(
      &ono_fs_atomic_write_sequence, 1, memory_order_relaxed);
    int formatted = snprintf(temporary_name, sizeof(temporary_name),
                             ".ono-write-%ld-%llu", (long)getpid(),
                             (unsigned long long)sequence);
    if (formatted < 0 || (size_t)formatted >= sizeof(temporary_name)) {
      free(path_copy);
      close(parent_descriptor);
      return ono_system_limit_result(operation, relative_string,
                                     "temporary filename is too large");
    }
    temporary_descriptor = openat(parent_descriptor, temporary_name,
                                  O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC |
                                  O_NOFOLLOW, 0666);
    if (temporary_descriptor >= 0) break;
    if (errno != EEXIST) {
      int error_code = errno;
      free(path_copy);
      close(parent_descriptor);
      return ono_system_errno_result(operation, relative_string, error_code);
    }
  }
  if (temporary_descriptor < 0) {
    free(path_copy);
    close(parent_descriptor);
    return ono_system_limit_result(operation, relative_string,
                                   "could not allocate a unique temporary file");
  }

  if (destination_exists &&
      fchmod(temporary_descriptor, destination_status.st_mode & 07777) != 0) {
    int error_code = errno;
    close(temporary_descriptor);
    unlinkat(parent_descriptor, temporary_name, 0);
    free(path_copy);
    close(parent_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }

  const char *data = ono_as_cstr(contents);
  size_t contents_length = (size_t)contents_length_value;
  size_t written = 0;
  while (written < contents_length) {
    ssize_t count = write(temporary_descriptor, data + written,
                          contents_length - written);
    if (count < 0 && errno == EINTR) continue;
    if (count <= 0) {
      int error_code = count < 0 ? errno : EIO;
      close(temporary_descriptor);
      unlinkat(parent_descriptor, temporary_name, 0);
      free(path_copy);
      close(parent_descriptor);
      return ono_system_errno_result(operation, relative_string, error_code);
    }
    written += (size_t)count;
  }
  if (fsync(temporary_descriptor) != 0) {
    int error_code = errno;
    close(temporary_descriptor);
    unlinkat(parent_descriptor, temporary_name, 0);
    free(path_copy);
    close(parent_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  if (close(temporary_descriptor) != 0) {
    int error_code = errno;
    unlinkat(parent_descriptor, temporary_name, 0);
    free(path_copy);
    close(parent_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  if (renameat(parent_descriptor, temporary_name,
               parent_descriptor, final_name) != 0) {
    int error_code = errno;
    unlinkat(parent_descriptor, temporary_name, 0);
    free(path_copy);
    close(parent_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  if (fsync(parent_descriptor) != 0) {
    int error_code = errno;
    free(path_copy);
    close(parent_descriptor);
    return ono_system_errno_result(operation, relative_string, error_code);
  }
  free(path_copy);
  close(parent_descriptor);
  return ono_v_ok(ono_v_adt0("Written"));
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

static bool ono_environment_entry_has_name(const char *entry,
                                           const char *name,
                                           size_t name_length) {
  return strncmp(entry, name, name_length) == 0 && entry[name_length] == '=';
}

static bool ono_environment_list_has_name_before(OnoVal variables,
                                                 int64_t before,
                                                 OnoVal name) {
  size_t name_length = (size_t)ono_string_len(name);
  const char *name_text = ono_as_cstr(name);
  for (int64_t index = 0; index < before; index++) {
    OnoVal prior_name = ono_field(ono_list_get(variables, index), "name");
    if ((size_t)ono_string_len(prior_name) == name_length
        && memcmp(ono_as_cstr(prior_name), name_text, name_length) == 0) {
      return true;
    }
  }
  return false;
}

static bool ono_environment_name_is_overridden(OnoVal variables,
                                               const char *entry) {
  int64_t count = ono_list_len(variables);
  for (int64_t index = 0; index < count; index++) {
    OnoVal name = ono_field(ono_list_get(variables, index), "name");
    if (ono_environment_entry_has_name(
          entry, ono_as_cstr(name), (size_t)ono_string_len(name))) {
      return true;
    }
  }
  return false;
}

static bool ono_environment_size_add(size_t *total, size_t amount,
                                     size_t maximum) {
  if (amount > maximum || *total > maximum - amount) return false;
  *total += amount;
  return true;
}

static char **ono_spawn_environment(OnoVal environment, size_t *count_out,
                                    bool *borrowed_out, int *error_out) {
  *count_out = 0;
  *borrowed_out = false;
  *error_out = 0;
  if (ono_is_tag(environment, "InheritEnvironment")) {
    *borrowed_out = true;
    return environ;
  }

  bool inherits = ono_is_tag(environment, "InheritEnvironmentWith");
  OnoVal variables = ono_field(
    environment, inherits ? "overrides" : "variables");
  int64_t variable_count = ono_list_len(variables);
  if (variable_count < 0 || variable_count > 65535) {
    *error_out = E2BIG;
    return NULL;
  }

  size_t inherited_count = 0;
  size_t encoded_bytes = 0;
  long argument_max_value = sysconf(_SC_ARG_MAX);
  size_t argument_max = argument_max_value > 0
    ? (size_t)argument_max_value
    : (size_t)1048576;
  if (inherits) {
    for (size_t index = 0; environ[index] != NULL; index++) {
      if (ono_environment_name_is_overridden(variables, environ[index])) continue;
      if (inherited_count == 65535
          || !ono_environment_size_add(
            &encoded_bytes, strlen(environ[index]) + 1, argument_max)) {
        *error_out = E2BIG;
        return NULL;
      }
      inherited_count++;
    }
  }
  if ((size_t)variable_count > 65535 - inherited_count) {
    *error_out = E2BIG;
    return NULL;
  }
  for (int64_t index = 0; index < variable_count; index++) {
    OnoVal variable = ono_list_get(variables, index);
    OnoVal name = ono_field(variable, "name");
    OnoVal value = ono_field(variable, "value");
    if (ono_environment_list_has_name_before(variables, index, name)) {
      *error_out = EINVAL;
      return NULL;
    }
    size_t name_length = (size_t)ono_string_len(name);
    size_t value_length = (size_t)ono_string_len(value);
    if (name_length > SIZE_MAX - value_length - 2
        || !ono_environment_size_add(
          &encoded_bytes, name_length + value_length + 2, argument_max)) {
      *error_out = E2BIG;
      return NULL;
    }
  }

  size_t count = inherited_count + (size_t)variable_count;
  char **result = calloc(count + 1, sizeof(char *));
  if (!result) {
    *error_out = ENOMEM;
    return NULL;
  }
  size_t output_index = 0;
  if (inherits) {
    for (size_t index = 0; environ[index] != NULL; index++) {
      if (ono_environment_name_is_overridden(variables, environ[index])) continue;
      result[output_index] = strdup(environ[index]);
      if (!result[output_index]) {
        *error_out = ENOMEM;
        break;
      }
      output_index++;
    }
  }
  for (int64_t i = 0; i < variable_count && *error_out == 0; i++) {
    OnoVal variable = ono_list_get(variables, i);
    OnoVal name = ono_field(variable, "name");
    OnoVal value = ono_field(variable, "value");
    size_t name_length = (size_t)ono_string_len(name);
    size_t value_length = (size_t)ono_string_len(value);
    result[output_index] = malloc(name_length + value_length + 2);
    if (!result[output_index]) {
      *error_out = ENOMEM;
      break;
    }
    memcpy(result[output_index], ono_as_cstr(name), name_length);
    result[output_index][name_length] = '=';
    memcpy(result[output_index] + name_length + 1, ono_as_cstr(value), value_length);
    result[output_index][name_length + value_length + 1] = '\0';
    output_index++;
  }
  if (*error_out != 0) {
    for (size_t i = 0; i < output_index; i++) free(result[i]);
    free(result);
    return NULL;
  }
  *count_out = count;
  return result;
}

static void ono_spawn_free_environment(char **environment, size_t count,
                                       bool borrowed) {
  if (borrowed || !environment) return;
  for (size_t i = 0; i < count; i++) free(environment[i]);
  free(environment);
}

OnoVal ono_posix_terminal_spawn(OnoVal request) {
  const char *operation = "terminal.spawn";
  OnoVal command = ono_field(request, "command");
  OnoVal program = ono_field(command, "program");
  OnoVal arguments = ono_field(command, "arguments");
  OnoVal executable_value = ono_is_tag(program, "SearchPath")
    ? ono_field(program, "name")
    : ono_path_string(ono_field(program, "path"));
  const char *executable = ono_as_cstr(executable_value);
  bool search_path = ono_is_tag(program, "SearchPath");
  OnoVal dimensions = ono_field(request, "dimensions");
  int64_t columns = ono_as_int(ono_field(dimensions, "columns"));
  int64_t rows = ono_as_int(ono_field(dimensions, "rows"));
  if (columns < 1 || columns > 1000 || rows < 1 || rows > 1000) {
    return ono_v_err(ono_system_error_value(
      "InvalidInput", operation, executable_value, EINVAL,
      "terminal columns and rows must each be between 1 and 1000"));
  }
  int64_t argument_count = ono_list_len(arguments);
  if (argument_count < 0 || argument_count > 65535) {
    return ono_system_limit_result(operation, executable_value,
                                   "too many process arguments");
  }
  char **argv = calloc((size_t)argument_count + 2, sizeof(char *));
  if (!argv) {
    return ono_system_limit_result(operation, executable_value,
                                   "out of memory preparing arguments");
  }
  argv[0] = (char *)executable;
  for (int64_t index = 0; index < argument_count; index++) {
    argv[index + 1] = (char *)ono_as_cstr(
      ono_field(ono_list_get(arguments, index), "value"));
  }

  OnoVal environment_value = ono_field(request, "environment");
  bool exact_environment = ono_is_tag(environment_value, "ExactEnvironment");
  if (search_path && exact_environment) {
    free(argv);
    return ono_v_err(ono_system_error_value(
      "Unsupported", operation, executable_value, 0,
      "PATH lookup with an exact terminal environment is unsupported; use an exact executable path"));
  }
  size_t environment_count = 0;
  bool borrowed_environment = false;
  int preparation_error = 0;
  char **environment = ono_spawn_environment(
    environment_value, &environment_count, &borrowed_environment,
    &preparation_error);
  if (!environment) {
    free(argv);
    return ono_system_errno_result("terminal.spawn.environment", executable_value,
                                   preparation_error);
  }
  struct winsize size;
  memset(&size, 0, sizeof(size));
  size.ws_col = (unsigned short)columns;
  size.ws_row = (unsigned short)rows;
  int master_descriptor = -1;
  int slave_descriptor = -1;
  char slave_name[1024];
  memset(slave_name, 0, sizeof(slave_name));
  if (openpty(&master_descriptor, &slave_descriptor, slave_name, NULL, &size) != 0) {
    int error_code = errno;
    ono_spawn_free_environment(environment, environment_count, borrowed_environment);
    free(argv);
    return ono_system_errno_result(operation, executable_value, error_code);
  }
  close(slave_descriptor);
  if (master_descriptor < 3) {
    int elevated = fcntl(master_descriptor, F_DUPFD_CLOEXEC, 3);
    int error_code = elevated < 0 ? errno : 0;
    close(master_descriptor);
    master_descriptor = elevated;
    if (master_descriptor < 0) {
      ono_spawn_free_environment(environment, environment_count, borrowed_environment);
      free(argv);
      return ono_system_errno_result(operation, executable_value, error_code);
    }
  }

  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attributes;
  int spawn_error = posix_spawn_file_actions_init(&actions);
  bool actions_initialized = spawn_error == 0;
  if (spawn_error == 0) spawn_error = posix_spawnattr_init(&attributes);
  bool attributes_initialized = spawn_error == 0;
  if (spawn_error == 0) {
    spawn_error = posix_spawn_file_actions_addclose(&actions, master_descriptor);
  }
  if (spawn_error == 0) {
    spawn_error = posix_spawn_file_actions_addopen(
      &actions, STDIN_FILENO, slave_name, O_RDWR, 0);
  }
  if (spawn_error == 0) {
    spawn_error = posix_spawn_file_actions_adddup2(
      &actions, STDIN_FILENO, STDOUT_FILENO);
  }
  if (spawn_error == 0) {
    spawn_error = posix_spawn_file_actions_adddup2(
      &actions, STDIN_FILENO, STDERR_FILENO);
  }
  OnoVal directory = ono_field(request, "workingDirectory");
  if (spawn_error == 0 && ono_is_tag(directory, "AtDirectory")) {
#ifdef __APPLE__
    OnoVal directory_path = ono_path_string(ono_field(directory, "path"));
    spawn_error = posix_spawn_file_actions_addchdir_np(
      &actions, ono_as_cstr(directory_path));
#else
    spawn_error = ENOTSUP;
#endif
  }
  short spawn_flags = 0;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
  spawn_flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
#ifdef POSIX_SPAWN_SETSID
  spawn_flags |= POSIX_SPAWN_SETSID;
#else
  if (spawn_error == 0) spawn_error = ENOTSUP;
#endif
  if (spawn_error == 0) {
    spawn_error = posix_spawnattr_setflags(&attributes, spawn_flags);
  }
  pid_t pid = -1;
  if (spawn_error == 0) {
    spawn_error = search_path
      ? posix_spawnp(&pid, executable, &actions, &attributes, argv, environment)
      : posix_spawn(&pid, executable, &actions, &attributes, argv, environment);
  }
  if (actions_initialized) posix_spawn_file_actions_destroy(&actions);
  if (attributes_initialized) posix_spawnattr_destroy(&attributes);
  ono_spawn_free_environment(environment, environment_count, borrowed_environment);
  free(argv);
  if (spawn_error != 0) {
    close(master_descriptor);
    return ono_system_errno_result(operation, executable_value, spawn_error);
  }
  ono_stream_set_cloexec(master_descriptor);
  ono_stream_set_nonblocking(master_descriptor);
  int input_descriptor = dup(master_descriptor);
  int control_descriptor = dup(master_descriptor);
  if (input_descriptor < 0 || control_descriptor < 0) {
    int error_code = errno;
    if (input_descriptor >= 0) close(input_descriptor);
    if (control_descriptor >= 0) close(control_descriptor);
    close(master_descriptor);
    if (kill(-pid, SIGKILL) != 0) (void)kill(pid, SIGKILL);
    int ignored_status = 0;
    while (waitpid(pid, &ignored_status, 0) < 0 && errno == EINTR) {}
    return ono_system_errno_result(operation, executable_value, error_code);
  }
  ono_stream_set_cloexec(input_descriptor);
  ono_stream_set_nonblocking(input_descriptor);
  ono_stream_disable_sigpipe(input_descriptor);
  ono_stream_set_cloexec(control_descriptor);

  const char *control_keys[1] = {"descriptor"};
  OnoVal control_values[1] = {ono_v_int(control_descriptor)};
  OnoVal control = ono_v_rec("TerminalControl", control_keys, control_values, 1);
  const char *keys[5] = {"process", "id", "input", "output", "control"};
  OnoVal values[5] = {
    ono_process_handle("ManagedGroup", pid),
    ono_process_id(pid),
    ono_stream_handle("StreamWriting", input_descriptor),
    ono_stream_handle("StreamReading", master_descriptor),
    control,
  };
  return ono_v_ok(ono_v_rec("TerminalProcess", keys, values, 5));
}

OnoVal ono_posix_terminal_resize(OnoVal control, OnoVal columns_value,
                                 OnoVal rows_value) {
  int64_t columns = ono_as_int(columns_value);
  int64_t rows = ono_as_int(rows_value);
  if (columns < 1 || columns > 1000 || rows < 1 || rows > 1000) {
    const char *keys[2] = {"control", "error"};
    OnoVal values[2] = {
      control,
      ono_system_error_value("InvalidInput", "terminal.resize", ono_v_unit(),
                             EINVAL,
                             "terminal columns and rows must each be between 1 and 1000"),
    };
    return ono_v_rec("TerminalResizeFailed", keys, values, 2);
  }
  struct winsize size;
  memset(&size, 0, sizeof(size));
  size.ws_col = (unsigned short)columns;
  size.ws_row = (unsigned short)rows;
  int descriptor = (int)ono_as_int(ono_field(control, "descriptor"));
  if (ioctl(descriptor, TIOCSWINSZ, &size) != 0) {
    const char *keys[2] = {"control", "error"};
    OnoVal values[2] = {
      control,
      ono_system_errno_value("terminal.resize", ono_v_unit(), errno),
    };
    return ono_v_rec("TerminalResizeFailed", keys, values, 2);
  }
  const char *keys[1] = {"control"};
  OnoVal values[1] = {control};
  return ono_v_rec("TerminalResized", keys, values, 1);
}

OnoVal ono_posix_terminal_close_control(OnoVal control) {
  int descriptor = (int)ono_as_int(ono_field(control, "descriptor"));
  if (close(descriptor) != 0) {
    return ono_system_errno_result("terminal.closeControl", ono_v_unit(), errno);
  }
  return ono_v_ok(ono_v_adt0("TerminalControlClosed"));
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
  size_t environment_count = 0;
  bool borrowed_environment = false;
  int preparation_error = 0;
  char **environment = ono_spawn_environment(environment_value, &environment_count,
                                             &borrowed_environment,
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
    ono_spawn_free_environment(environment, environment_count, borrowed_environment);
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
  ono_spawn_free_environment(environment, environment_count, borrowed_environment);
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

/* ── ono:date POSIX kernel ───────────────────────────────────────────── */

typedef struct {
  int64_t year;
  int month;
  int day;
  int hour;
  int minute;
  int second;
  int millisecond;
  int weekday;
} OnoDateParts;

static int64_t ono_floor_div_i64(int64_t value, int64_t divisor) {
  int64_t quotient = value / divisor;
  int64_t remainder = value % divisor;
  return remainder < 0 ? quotient - 1 : quotient;
}

/* Howard Hinnant's proleptic Gregorian civil calendar algorithms. */
static int64_t ono_days_from_civil(int64_t year, unsigned month, unsigned day) {
  year -= month <= 2;
  int64_t era = (year >= 0 ? year : year - 399) / 400;
  unsigned yoe = (unsigned)(year - era * 400);
  unsigned doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
  unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  return era * 146097 + (int64_t)doe - 719468;
}

static void ono_civil_from_days(int64_t days, int64_t *year,
                                unsigned *month, unsigned *day) {
  days += 719468;
  int64_t era = (days >= 0 ? days : days - 146096) / 146097;
  unsigned doe = (unsigned)(days - era * 146097);
  unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  int64_t y = (int64_t)yoe + era * 400;
  unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  unsigned mp = (5 * doy + 2) / 153;
  *day = doy - (153 * mp + 2) / 5 + 1;
  *month = mp + (mp < 10 ? 3 : -9);
  *year = y + (*month <= 2);
}

static int64_t ono_date_utc_ms_parts(int64_t year, int64_t month_zero,
                                     int64_t day, int64_t hour,
                                     int64_t minute, int64_t second,
                                     int64_t millisecond) {
  if (year >= 0 && year <= 99) year += 1900;
  int64_t normalized_year = year + ono_floor_div_i64(month_zero, 12);
  int64_t normalized_month = month_zero - ono_floor_div_i64(month_zero, 12) * 12;
  __int128 days = (__int128)ono_days_from_civil(
    normalized_year, (unsigned)(normalized_month + 1), 1) + day - 1;
  __int128 total = days * 86400000 + (__int128)hour * 3600000
    + (__int128)minute * 60000 + (__int128)second * 1000 + millisecond;
  if (total > INT64_MAX) return INT64_MAX;
  if (total < INT64_MIN) return INT64_MIN;
  return (int64_t)total;
}

static int64_t ono_date_utc_ms(OnoVal parts) {
  return ono_date_utc_ms_parts(
    ono_as_int(ono_field(parts, "year")), ono_as_int(ono_field(parts, "month")),
    ono_as_int(ono_field(parts, "day")), ono_as_int(ono_field(parts, "hour")),
    ono_as_int(ono_field(parts, "minute")), ono_as_int(ono_field(parts, "second")),
    ono_as_int(ono_field(parts, "millisecond")));
}

static void ono_date_utc_parts(int64_t milliseconds, OnoDateParts *parts) {
  int64_t days = ono_floor_div_i64(milliseconds, 86400000);
  int64_t within = milliseconds - days * 86400000;
  unsigned month, day;
  ono_civil_from_days(days, &parts->year, &month, &day);
  parts->month = (int)month - 1;
  parts->day = (int)day;
  parts->hour = (int)(within / 3600000);
  within %= 3600000;
  parts->minute = (int)(within / 60000);
  within %= 60000;
  parts->second = (int)(within / 1000);
  parts->millisecond = (int)(within % 1000);
  int64_t weekday = (days + 4) % 7;
  parts->weekday = (int)(weekday < 0 ? weekday + 7 : weekday);
}

static bool ono_date_local_parts(int64_t milliseconds, OnoDateParts *parts) {
  int64_t seconds = ono_floor_div_i64(milliseconds, 1000);
  time_t instant = (time_t)seconds;
  if ((int64_t)instant != seconds) return false;
  struct tm local;
  if (!localtime_r(&instant, &local)) return false;
  parts->year = local.tm_year + 1900;
  parts->month = local.tm_mon;
  parts->day = local.tm_mday;
  parts->hour = local.tm_hour;
  parts->minute = local.tm_min;
  parts->second = local.tm_sec;
  parts->millisecond = (int)(milliseconds - seconds * 1000);
  parts->weekday = local.tm_wday;
  return true;
}

static OnoVal ono_date_parse_error(const char *source) {
  const char *prefix = "unparsable date: ";
  size_t source_length = strlen(source);
  size_t prefix_length = strlen(prefix);
  char *message = malloc(prefix_length + source_length + 1);
  if (!message) abort();
  memcpy(message, prefix, prefix_length);
  memcpy(message + prefix_length, source, source_length + 1);
  const char *keys[1] = {"message"};
  OnoVal values[1] = {ono_v_str(message, (int64_t)(prefix_length + source_length))};
  free(message);
  return ono_v_err(ono_v_rec("ParseError", keys, values, 1));
}

static bool ono_date_digits(const char *source, size_t length, size_t at,
                            size_t count, int *out) {
  if (at > length || count > length - at) return false;
  int value = 0;
  for (size_t i = 0; i < count; i++) {
    char byte = source[at + i];
    if (byte < '0' || byte > '9') return false;
    value = value * 10 + byte - '0';
  }
  *out = value;
  return true;
}

static bool ono_date_leap(int year) {
  return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
}

static int ono_date_month_days(int year, int month) {
  static const int lengths[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
  return month == 2 && ono_date_leap(year) ? 29 : lengths[month - 1];
}

OnoVal ono_date_now_ms(OnoVal unused) {
  (void)unused;
  struct timespec now;
  if (clock_gettime(CLOCK_REALTIME, &now) != 0) ono_panic("date.now: clock failed");
  return ono_v_int((int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000);
}

OnoVal ono_date_parse(OnoVal input) {
  const char *source = ono_as_cstr(input);
  size_t length = (size_t)ono_string_len(input);
  int year, month, day;
  if (length < 10 || !ono_date_digits(source, length, 0, 4, &year)
      || source[4] != '-' || !ono_date_digits(source, length, 5, 2, &month)
      || source[7] != '-' || !ono_date_digits(source, length, 8, 2, &day)
      || month < 1 || month > 12 || day < 1
      || day > ono_date_month_days(year, month)) {
    return ono_date_parse_error(source);
  }
  if (length == 10) {
    return ono_v_ok(ono_v_int(ono_date_utc_ms_parts(year, month - 1, day, 0, 0, 0, 0)));
  }
  if (source[10] != 'T' && source[10] != ' ') return ono_date_parse_error(source);
  int hour, minute, second = 0, millisecond = 0;
  if (!ono_date_digits(source, length, 11, 2, &hour) || source[13] != ':'
      || !ono_date_digits(source, length, 14, 2, &minute)
      || hour > 23 || minute > 59) return ono_date_parse_error(source);
  size_t at = 16;
  if (at < length && source[at] == ':') {
    if (!ono_date_digits(source, length, at + 1, 2, &second) || second > 59) {
      return ono_date_parse_error(source);
    }
    at += 3;
  }
  if (at < length && source[at] == '.') {
    at++;
    size_t digits = 0;
    while (at < length && source[at] >= '0' && source[at] <= '9') {
      if (digits < 3) millisecond = millisecond * 10 + source[at] - '0';
      digits++;
      at++;
    }
    if (digits == 0) return ono_date_parse_error(source);
    if (digits == 1) millisecond *= 100;
    else if (digits == 2) millisecond *= 10;
  }
  int offset_minutes = 0;
  bool local = at == length;
  if (!local) {
    if (source[at] == 'Z' && at + 1 == length) {
      at++;
    } else if ((source[at] == '+' || source[at] == '-') && at + 6 == length) {
      int offset_hour, offset_minute;
      if (!ono_date_digits(source, length, at + 1, 2, &offset_hour)
          || source[at + 3] != ':'
          || !ono_date_digits(source, length, at + 4, 2, &offset_minute)
          || offset_hour > 23 || offset_minute > 59) {
        return ono_date_parse_error(source);
      }
      offset_minutes = offset_hour * 60 + offset_minute;
      if (source[at] == '-') offset_minutes = -offset_minutes;
      at += 6;
    } else {
      return ono_date_parse_error(source);
    }
  }
  if (at != length) return ono_date_parse_error(source);
  int64_t milliseconds;
  if (local) {
    struct tm value;
    memset(&value, 0, sizeof value);
    value.tm_year = year - 1900;
    value.tm_mon = month - 1;
    value.tm_mday = day;
    value.tm_hour = hour;
    value.tm_min = minute;
    value.tm_sec = second;
    value.tm_isdst = -1;
    time_t seconds = mktime(&value);
    if (seconds == (time_t)-1) return ono_date_parse_error(source);
    milliseconds = (int64_t)seconds * 1000 + millisecond;
  } else {
    milliseconds = ono_date_utc_ms_parts(year, month - 1, day, hour, minute,
                                         second, millisecond)
      - (int64_t)offset_minutes * 60000;
  }
  return ono_v_ok(ono_v_int(milliseconds));
}

OnoVal ono_date_utc(OnoVal parts) { return ono_v_int(ono_date_utc_ms(parts)); }

OnoVal ono_date_from_local(OnoVal parts) {
  struct tm value;
  memset(&value, 0, sizeof value);
  int64_t year = ono_as_int(ono_field(parts, "year"));
  if (year >= 0 && year <= 99) year += 1900;
  value.tm_year = (int)year - 1900;
  value.tm_mon = (int)ono_as_int(ono_field(parts, "month"));
  value.tm_mday = (int)ono_as_int(ono_field(parts, "day"));
  value.tm_hour = (int)ono_as_int(ono_field(parts, "hour"));
  value.tm_min = (int)ono_as_int(ono_field(parts, "minute"));
  value.tm_sec = (int)ono_as_int(ono_field(parts, "second"));
  value.tm_isdst = -1;
  time_t seconds = mktime(&value);
  return ono_v_int((int64_t)seconds * 1000
    + ono_as_int(ono_field(parts, "millisecond")));
}

static OnoVal ono_date_part(OnoVal milliseconds, int field, bool utc) {
  OnoDateParts parts;
  if (utc) ono_date_utc_parts(ono_as_int(milliseconds), &parts);
  else if (!ono_date_local_parts(ono_as_int(milliseconds), &parts)) {
    ono_panic("date accessor: instant is outside host range");
  }
  int64_t value = field == 0 ? parts.year : field == 1 ? parts.month
    : field == 2 ? parts.day : field == 3 ? parts.weekday
    : field == 4 ? parts.hour : field == 5 ? parts.minute
    : field == 6 ? parts.second : parts.millisecond;
  return ono_v_int(value);
}

#define ONO_DATE_ACCESSOR(name, field, utc) \
  OnoVal name(OnoVal milliseconds) { return ono_date_part(milliseconds, field, utc); }
ONO_DATE_ACCESSOR(ono_date_get_full_year, 0, false)
ONO_DATE_ACCESSOR(ono_date_get_month, 1, false)
ONO_DATE_ACCESSOR(ono_date_get_date, 2, false)
ONO_DATE_ACCESSOR(ono_date_get_day, 3, false)
ONO_DATE_ACCESSOR(ono_date_get_hours, 4, false)
ONO_DATE_ACCESSOR(ono_date_get_minutes, 5, false)
ONO_DATE_ACCESSOR(ono_date_get_seconds, 6, false)
ONO_DATE_ACCESSOR(ono_date_get_milliseconds, 7, false)
ONO_DATE_ACCESSOR(ono_date_get_utc_full_year, 0, true)
ONO_DATE_ACCESSOR(ono_date_get_utc_month, 1, true)
ONO_DATE_ACCESSOR(ono_date_get_utc_date, 2, true)
ONO_DATE_ACCESSOR(ono_date_get_utc_day, 3, true)
ONO_DATE_ACCESSOR(ono_date_get_utc_hours, 4, true)
ONO_DATE_ACCESSOR(ono_date_get_utc_minutes, 5, true)
ONO_DATE_ACCESSOR(ono_date_get_utc_seconds, 6, true)
ONO_DATE_ACCESSOR(ono_date_get_utc_milliseconds, 7, true)
#undef ONO_DATE_ACCESSOR

OnoVal ono_date_get_timezone_offset(OnoVal milliseconds) {
  int64_t ms = ono_as_int(milliseconds);
  OnoDateParts local;
  if (!ono_date_local_parts(ms, &local)) {
    ono_panic("date.getTimezoneOffset: instant is outside host range");
  }
  int64_t local_as_utc = ono_date_utc_ms_parts(
    local.year, local.month, local.day, local.hour, local.minute,
    local.second, local.millisecond);
  return ono_v_int((ms - local_as_utc) / 60000);
}

OnoVal ono_date_to_iso_string(OnoVal milliseconds) {
  OnoDateParts parts;
  ono_date_utc_parts(ono_as_int(milliseconds), &parts);
  char buffer[48];
  int length = parts.year >= 0 && parts.year <= 9999
    ? snprintf(buffer, sizeof buffer, "%04lld-%02d-%02dT%02d:%02d:%02d.%03dZ",
               (long long)parts.year, parts.month + 1, parts.day, parts.hour,
               parts.minute, parts.second, parts.millisecond)
    : snprintf(buffer, sizeof buffer, "%+07lld-%02d-%02dT%02d:%02d:%02d.%03dZ",
               (long long)parts.year, parts.month + 1, parts.day, parts.hour,
               parts.minute, parts.second, parts.millisecond);
  return ono_v_str(buffer, length);
}

OnoVal ono_date_to_utc_string(OnoVal milliseconds) {
  static const char *weekdays[7] = {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
  static const char *months[12] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                   "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
  OnoDateParts parts;
  ono_date_utc_parts(ono_as_int(milliseconds), &parts);
  char buffer[48];
  int length = snprintf(buffer, sizeof buffer, "%s, %02d %s %04lld %02d:%02d:%02d GMT",
                        weekdays[parts.weekday], parts.day, months[parts.month],
                        (long long)parts.year, parts.hour, parts.minute, parts.second);
  return ono_v_str(buffer, length);
}

static OnoVal ono_date_local_format(OnoVal milliseconds, const char *format) {
  int64_t seconds = ono_floor_div_i64(ono_as_int(milliseconds), 1000);
  time_t instant = (time_t)seconds;
  struct tm local;
  if ((int64_t)instant != seconds || !localtime_r(&instant, &local)) {
    ono_panic("date formatting: instant is outside host range");
  }
  char buffer[128];
  size_t length = strftime(buffer, sizeof buffer, format, &local);
  if (length == 0) ono_panic("date formatting failed");
  return ono_v_str(buffer, (int64_t)length);
}

OnoVal ono_date_to_string(OnoVal milliseconds) {
  return ono_date_local_format(milliseconds, "%a %b %d %Y %H:%M:%S GMT%z (%Z)");
}
OnoVal ono_date_to_date_string(OnoVal milliseconds) {
  return ono_date_local_format(milliseconds, "%a %b %d %Y");
}
OnoVal ono_date_to_time_string(OnoVal milliseconds) {
  return ono_date_local_format(milliseconds, "%H:%M:%S GMT%z (%Z)");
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

/* ── ono:crypto POSIX kernel (SHA-1/256, HMAC, PBKDF2, codecs) ─────── */

static uint32_t ono_rotl32(uint32_t value, unsigned bits) {
  return (value << bits) | (value >> (32 - bits));
}

static void ono_sha1(const unsigned char *data, size_t length,
                     unsigned char output[20]) {
  uint32_t state[5] = {
    0x67452301u, 0xefcdab89u, 0x98badcfeu, 0x10325476u, 0xc3d2e1f0u,
  };
  if (length > (UINT64_MAX - 9) / 8) ono_panic("crypto.sha1 input too large");
  size_t padded = length + 1;
  while (padded % 64 != 56) padded++;
  if (padded > SIZE_MAX - 8) ono_panic("crypto.sha1 input too large");
  size_t total = padded + 8;
  unsigned char *message = calloc(total, 1);
  if (!message) ono_panic("crypto.sha1 workspace allocation failed");
  if (length > 0) memcpy(message, data, length);
  message[length] = 0x80;
  uint64_t bits = (uint64_t)length * 8;
  for (size_t i = 0; i < 8; i++) message[total - 1 - i] = (unsigned char)(bits >> (i * 8));
  for (size_t offset = 0; offset < total; offset += 64) {
    uint32_t words[80];
    for (size_t i = 0; i < 16; i++) {
      size_t at = offset + i * 4;
      words[i] = ((uint32_t)message[at] << 24)
        | ((uint32_t)message[at + 1] << 16)
        | ((uint32_t)message[at + 2] << 8) | message[at + 3];
    }
    for (size_t i = 16; i < 80; i++) {
      words[i] = ono_rotl32(words[i - 3] ^ words[i - 8] ^ words[i - 14] ^ words[i - 16], 1);
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3], e = state[4];
    for (size_t i = 0; i < 80; i++) {
      uint32_t f, constant;
      if (i < 20) { f = (b & c) | ((~b) & d); constant = 0x5a827999u; }
      else if (i < 40) { f = b ^ c ^ d; constant = 0x6ed9eba1u; }
      else if (i < 60) { f = (b & c) | (b & d) | (c & d); constant = 0x8f1bbcdcu; }
      else { f = b ^ c ^ d; constant = 0xca62c1d6u; }
      uint32_t next = ono_rotl32(a, 5) + f + e + constant + words[i];
      e = d; d = c; c = ono_rotl32(b, 30); b = a; a = next;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d; state[4] += e;
  }
  free(message);
  for (size_t i = 0; i < 5; i++) {
    output[i * 4] = (unsigned char)(state[i] >> 24);
    output[i * 4 + 1] = (unsigned char)(state[i] >> 16);
    output[i * 4 + 2] = (unsigned char)(state[i] >> 8);
    output[i * 4 + 3] = (unsigned char)state[i];
  }
}

typedef struct {
  uint32_t state[8];
  uint64_t bit_length;
  unsigned char block[64];
  size_t block_length;
} OnoSha256;

static uint32_t ono_rotr32(uint32_t value, unsigned bits) {
  return (value >> bits) | (value << (32 - bits));
}

static void ono_sha256_transform(OnoSha256 *hash, const unsigned char block[64]) {
  static const uint32_t constants[64] = {
    0x428a2f98u,0x71374491u,0xb5c0fbcfu,0xe9b5dba5u,0x3956c25bu,0x59f111f1u,0x923f82a4u,0xab1c5ed5u,
    0xd807aa98u,0x12835b01u,0x243185beu,0x550c7dc3u,0x72be5d74u,0x80deb1feu,0x9bdc06a7u,0xc19bf174u,
    0xe49b69c1u,0xefbe4786u,0x0fc19dc6u,0x240ca1ccu,0x2de92c6fu,0x4a7484aau,0x5cb0a9dcu,0x76f988dau,
    0x983e5152u,0xa831c66du,0xb00327c8u,0xbf597fc7u,0xc6e00bf3u,0xd5a79147u,0x06ca6351u,0x14292967u,
    0x27b70a85u,0x2e1b2138u,0x4d2c6dfcu,0x53380d13u,0x650a7354u,0x766a0abbu,0x81c2c92eu,0x92722c85u,
    0xa2bfe8a1u,0xa81a664bu,0xc24b8b70u,0xc76c51a3u,0xd192e819u,0xd6990624u,0xf40e3585u,0x106aa070u,
    0x19a4c116u,0x1e376c08u,0x2748774cu,0x34b0bcb5u,0x391c0cb3u,0x4ed8aa4au,0x5b9cca4fu,0x682e6ff3u,
    0x748f82eeu,0x78a5636fu,0x84c87814u,0x8cc70208u,0x90befffau,0xa4506cebu,0xbef9a3f7u,0xc67178f2u,
  };
  uint32_t words[64];
  for (size_t i = 0; i < 16; i++) {
    words[i] = ((uint32_t)block[i * 4] << 24)
      | ((uint32_t)block[i * 4 + 1] << 16)
      | ((uint32_t)block[i * 4 + 2] << 8) | block[i * 4 + 3];
  }
  for (size_t i = 16; i < 64; i++) {
    uint32_t s0 = ono_rotr32(words[i - 15], 7) ^ ono_rotr32(words[i - 15], 18)
      ^ (words[i - 15] >> 3);
    uint32_t s1 = ono_rotr32(words[i - 2], 17) ^ ono_rotr32(words[i - 2], 19)
      ^ (words[i - 2] >> 10);
    words[i] = words[i - 16] + s0 + words[i - 7] + s1;
  }
  uint32_t a = hash->state[0], b = hash->state[1], c = hash->state[2], d = hash->state[3];
  uint32_t e = hash->state[4], f = hash->state[5], g = hash->state[6], h = hash->state[7];
  for (size_t i = 0; i < 64; i++) {
    uint32_t sum1 = ono_rotr32(e, 6) ^ ono_rotr32(e, 11) ^ ono_rotr32(e, 25);
    uint32_t choice = (e & f) ^ (~e & g);
    uint32_t temp1 = h + sum1 + choice + constants[i] + words[i];
    uint32_t sum0 = ono_rotr32(a, 2) ^ ono_rotr32(a, 13) ^ ono_rotr32(a, 22);
    uint32_t majority = (a & b) ^ (a & c) ^ (b & c);
    uint32_t temp2 = sum0 + majority;
    h = g; g = f; f = e; e = d + temp1;
    d = c; c = b; b = a; a = temp1 + temp2;
  }
  hash->state[0] += a; hash->state[1] += b; hash->state[2] += c; hash->state[3] += d;
  hash->state[4] += e; hash->state[5] += f; hash->state[6] += g; hash->state[7] += h;
}

static void ono_sha256_init(OnoSha256 *hash) {
  static const uint32_t initial[8] = {
    0x6a09e667u,0xbb67ae85u,0x3c6ef372u,0xa54ff53au,
    0x510e527fu,0x9b05688cu,0x1f83d9abu,0x5be0cd19u,
  };
  memcpy(hash->state, initial, sizeof initial);
  hash->bit_length = 0;
  hash->block_length = 0;
}

static void ono_sha256_update(OnoSha256 *hash, const unsigned char *data, size_t length) {
  for (size_t i = 0; i < length; i++) {
    hash->block[hash->block_length++] = data[i];
    if (hash->block_length == 64) {
      ono_sha256_transform(hash, hash->block);
      hash->bit_length += 512;
      hash->block_length = 0;
    }
  }
}

static void ono_sha256_final(OnoSha256 *hash, unsigned char output[32]) {
  hash->bit_length += hash->block_length * 8;
  hash->block[hash->block_length++] = 0x80;
  if (hash->block_length > 56) {
    while (hash->block_length < 64) hash->block[hash->block_length++] = 0;
    ono_sha256_transform(hash, hash->block);
    hash->block_length = 0;
  }
  while (hash->block_length < 56) hash->block[hash->block_length++] = 0;
  for (size_t i = 0; i < 8; i++) {
    hash->block[63 - i] = (unsigned char)(hash->bit_length >> (i * 8));
  }
  ono_sha256_transform(hash, hash->block);
  for (size_t i = 0; i < 8; i++) {
    output[i * 4] = (unsigned char)(hash->state[i] >> 24);
    output[i * 4 + 1] = (unsigned char)(hash->state[i] >> 16);
    output[i * 4 + 2] = (unsigned char)(hash->state[i] >> 8);
    output[i * 4 + 3] = (unsigned char)hash->state[i];
  }
}

static void ono_sha256(const unsigned char *data, size_t length,
                       unsigned char output[32]) {
  OnoSha256 hash;
  ono_sha256_init(&hash);
  ono_sha256_update(&hash, data, length);
  ono_sha256_final(&hash, output);
}

static void ono_hmac_sha256(const unsigned char *key, size_t key_length,
                            const unsigned char *data, size_t data_length,
                            unsigned char output[32]) {
  unsigned char normalized[64];
  memset(normalized, 0, sizeof normalized);
  if (key_length > 64) ono_sha256(key, key_length, normalized);
  else if (key_length > 0) memcpy(normalized, key, key_length);
  unsigned char inner_pad[64], outer_pad[64];
  for (size_t i = 0; i < 64; i++) {
    inner_pad[i] = normalized[i] ^ 0x36;
    outer_pad[i] = normalized[i] ^ 0x5c;
  }
  OnoSha256 hash;
  unsigned char inner[32];
  ono_sha256_init(&hash);
  ono_sha256_update(&hash, inner_pad, sizeof inner_pad);
  ono_sha256_update(&hash, data, data_length);
  ono_sha256_final(&hash, inner);
  ono_sha256_init(&hash);
  ono_sha256_update(&hash, outer_pad, sizeof outer_pad);
  ono_sha256_update(&hash, inner, sizeof inner);
  ono_sha256_final(&hash, output);
}

static OnoVal ono_crypto_error(const char *message) {
  const char *keys[1] = {"message"};
  OnoVal values[1] = {ono_v_str(message, (int64_t)strlen(message))};
  return ono_v_err(ono_v_rec("CryptoError", keys, values, 1));
}

OnoVal ono_crypto_sha256(OnoVal input) {
  unsigned char digest[32];
  ono_sha256((const unsigned char *)ono_as_cstr(input),
             (size_t)ono_string_len(input), digest);
  return ono_v_ok(ono_v_str((const char *)digest, sizeof digest));
}

OnoVal ono_crypto_sha1(OnoVal input) {
  unsigned char digest[20];
  ono_sha1((const unsigned char *)ono_as_cstr(input),
           (size_t)ono_string_len(input), digest);
  return ono_v_ok(ono_v_str((const char *)digest, sizeof digest));
}

OnoVal ono_crypto_hmac_sha256(OnoVal key, OnoVal data) {
  unsigned char digest[32];
  ono_hmac_sha256((const unsigned char *)ono_as_cstr(key),
                  (size_t)ono_string_len(key),
                  (const unsigned char *)ono_as_cstr(data),
                  (size_t)ono_string_len(data), digest);
  return ono_v_ok(ono_v_str((const char *)digest, sizeof digest));
}

OnoVal ono_crypto_pbkdf2_sha256(OnoVal password, OnoVal salt,
                                OnoVal iteration_value, OnoVal length_value) {
  int64_t iterations = ono_as_int(iteration_value);
  int64_t output_length = ono_as_int(length_value);
  if (iterations < 1 || iterations > 1000000) {
    return ono_crypto_error("crypto.pbkdf2Sha256: iterations must be between 1 and 1000000");
  }
  if (output_length < 1 || output_length > 1024) {
    return ono_crypto_error("crypto.pbkdf2Sha256: keyLength must be between 1 and 1024");
  }
  size_t salt_length = (size_t)ono_string_len(salt);
  if (salt_length > SIZE_MAX - 4) return ono_crypto_error("crypto.pbkdf2Sha256: salt too large");
  unsigned char *salt_block = malloc(salt_length + 4);
  unsigned char *output = malloc((size_t)output_length);
  if (!salt_block || !output) {
    free(salt_block); free(output);
    return ono_crypto_error("crypto.pbkdf2Sha256: out of memory");
  }
  memcpy(salt_block, ono_as_cstr(salt), salt_length);
  const unsigned char *password_bytes = (const unsigned char *)ono_as_cstr(password);
  size_t password_length = (size_t)ono_string_len(password);
  size_t produced = 0;
  for (uint32_t block = 1; produced < (size_t)output_length; block++) {
    salt_block[salt_length] = (unsigned char)(block >> 24);
    salt_block[salt_length + 1] = (unsigned char)(block >> 16);
    salt_block[salt_length + 2] = (unsigned char)(block >> 8);
    salt_block[salt_length + 3] = (unsigned char)block;
    unsigned char u[32], accumulated[32];
    ono_hmac_sha256(password_bytes, password_length, salt_block, salt_length + 4, u);
    memcpy(accumulated, u, sizeof accumulated);
    for (int64_t round = 1; round < iterations; round++) {
      ono_hmac_sha256(password_bytes, password_length, u, sizeof u, u);
      for (size_t i = 0; i < sizeof u; i++) accumulated[i] ^= u[i];
    }
    size_t count = (size_t)output_length - produced;
    if (count > sizeof accumulated) count = sizeof accumulated;
    memcpy(output + produced, accumulated, count);
    produced += count;
  }
  OnoVal result = ono_v_ok(ono_v_str((const char *)output, output_length));
  free(output); free(salt_block);
  return result;
}

OnoVal ono_crypto_random_bytes(OnoVal count_value) {
  int64_t count = ono_as_int(count_value);
  if (count < 0 || count > 64 * 1024 * 1024) {
    return ono_crypto_error("crypto.randomBytes: count must be between 0 and 67108864");
  }
  char *output = malloc(count == 0 ? 1 : (size_t)count);
  if (!output) return ono_crypto_error("crypto.randomBytes: out of memory");
  int descriptor = open("/dev/urandom", O_RDONLY);
  if (descriptor < 0) {
    free(output);
    return ono_crypto_error("crypto.randomBytes: cannot open system RNG");
  }
  size_t offset = 0;
  while (offset < (size_t)count) {
    ssize_t received = read(descriptor, output + offset, (size_t)count - offset);
    if (received < 0 && errno == EINTR) continue;
    if (received <= 0) {
      close(descriptor); free(output);
      return ono_crypto_error("crypto.randomBytes: system RNG read failed");
    }
    offset += (size_t)received;
  }
  close(descriptor);
  OnoVal result = ono_v_ok(ono_v_str(output, count));
  free(output);
  return result;
}

OnoVal ono_crypto_encode_base64(OnoVal input) {
  static const char alphabet[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  const unsigned char *data = (const unsigned char *)ono_as_cstr(input);
  size_t length = (size_t)ono_string_len(input);
  if (length > (SIZE_MAX - 2) / 3) ono_panic("crypto.encodeBase64: input too large");
  size_t output_length = ((length + 2) / 3) * 4;
  char *output = malloc(output_length == 0 ? 1 : output_length);
  if (!output) abort();
  size_t at = 0, out = 0;
  while (at < length) {
    size_t remaining = length - at;
    uint32_t value = (uint32_t)data[at] << 16;
    if (remaining > 1) value |= (uint32_t)data[at + 1] << 8;
    if (remaining > 2) value |= data[at + 2];
    output[out++] = alphabet[(value >> 18) & 63];
    output[out++] = alphabet[(value >> 12) & 63];
    output[out++] = remaining > 1 ? alphabet[(value >> 6) & 63] : '=';
    output[out++] = remaining > 2 ? alphabet[value & 63] : '=';
    at += remaining > 2 ? 3 : remaining;
  }
  OnoVal result = ono_v_str(output, (int64_t)output_length);
  free(output);
  return result;
}

static int ono_base64_value(unsigned char byte) {
  if (byte >= 'A' && byte <= 'Z') return byte - 'A';
  if (byte >= 'a' && byte <= 'z') return byte - 'a' + 26;
  if (byte >= '0' && byte <= '9') return byte - '0' + 52;
  if (byte == '+') return 62;
  if (byte == '/') return 63;
  return -1;
}

OnoVal ono_crypto_decode_base64(OnoVal input) {
  const unsigned char *source = (const unsigned char *)ono_as_cstr(input);
  size_t length = (size_t)ono_string_len(input);
  if (length % 4 != 0) return ono_crypto_error("crypto.decodeBase64: invalid length");
  size_t padding = length > 0 && source[length - 1] == '=' ? 1 : 0;
  if (length > 1 && source[length - 2] == '=') padding++;
  size_t output_length = length / 4 * 3 - padding;
  unsigned char *output = malloc(output_length == 0 ? 1 : output_length);
  if (!output) return ono_crypto_error("crypto.decodeBase64: out of memory");
  size_t out = 0;
  for (size_t at = 0; at < length; at += 4) {
    int a = ono_base64_value(source[at]);
    int b = ono_base64_value(source[at + 1]);
    int c = source[at + 2] == '=' ? 0 : ono_base64_value(source[at + 2]);
    int d = source[at + 3] == '=' ? 0 : ono_base64_value(source[at + 3]);
    bool final = at + 4 == length;
    bool valid_padding = (!final && source[at + 2] != '=' && source[at + 3] != '=')
      || (final && !(source[at + 2] == '=' && source[at + 3] != '='));
    if (a < 0 || b < 0 || c < 0 || d < 0 || !valid_padding) {
      free(output);
      return ono_crypto_error("crypto.decodeBase64: invalid character or padding");
    }
    uint32_t value = ((uint32_t)a << 18) | ((uint32_t)b << 12)
      | ((uint32_t)c << 6) | (uint32_t)d;
    if (out < output_length) output[out++] = (unsigned char)(value >> 16);
    if (out < output_length) output[out++] = (unsigned char)(value >> 8);
    if (out < output_length) output[out++] = (unsigned char)value;
  }
  OnoVal result = ono_v_ok(ono_v_str((const char *)output, (int64_t)output_length));
  free(output);
  return result;
}

OnoVal ono_crypto_xor(OnoVal left, OnoVal right) {
  int64_t length = ono_string_len(left);
  if (length != ono_string_len(right)) return ono_crypto_error("crypto.xor: lengths differ");
  unsigned char *output = malloc(length == 0 ? 1 : (size_t)length);
  if (!output) return ono_crypto_error("crypto.xor: out of memory");
  const unsigned char *a = (const unsigned char *)ono_as_cstr(left);
  const unsigned char *b = (const unsigned char *)ono_as_cstr(right);
  for (int64_t i = 0; i < length; i++) output[i] = a[i] ^ b[i];
  OnoVal result = ono_v_ok(ono_v_str((const char *)output, length));
  free(output);
  return result;
}

OnoVal ono_crypto_secure_equal(OnoVal left, OnoVal right) {
  int64_t left_length = ono_string_len(left);
  int64_t right_length = ono_string_len(right);
  size_t maximum = left_length > right_length ? (size_t)left_length : (size_t)right_length;
  const unsigned char *a = (const unsigned char *)ono_as_cstr(left);
  const unsigned char *b = (const unsigned char *)ono_as_cstr(right);
  unsigned int difference = (unsigned int)(left_length ^ right_length);
  for (size_t index = 0; index < maximum; index++) {
    unsigned char av = index < (size_t)left_length ? a[index] : 0;
    unsigned char bv = index < (size_t)right_length ? b[index] : 0;
    difference |= (unsigned int)(av ^ bv);
  }
  return ono_v_bool(difference == 0);
}

/* Signature verification is loaded from the host's OpenSSL/libcrypto at the
 * point of use. This keeps ordinary Ono binaries free from a hard crypto
 * dependency while still using the platform's maintained, constant-time
 * implementation for public-key operations. */
typedef void *(*OnoD2iPubkeyFn)(void **, const unsigned char **, long);
typedef void *(*OnoMdCtxNewFn)(void);
typedef void (*OnoMdCtxFreeFn)(void *);
typedef int (*OnoDigestVerifyInitFn)(void *, void **, const void *, void *, void *);
typedef int (*OnoDigestVerifyFn)(void *, const unsigned char *, size_t,
                                const unsigned char *, size_t);
typedef const void *(*OnoSha256Fn)(void);
typedef void (*OnoPkeyFreeFn)(void *);
typedef void *(*OnoCipherCtxNewFn)(void);
typedef void (*OnoCipherCtxFreeFn)(void *);
typedef const void *(*OnoAes256GcmFn)(void);
typedef int (*OnoCipherInitFn)(void *, const void *, void *,
                              const unsigned char *, const unsigned char *);
typedef int (*OnoCipherUpdateFn)(void *, unsigned char *, int *,
                                const unsigned char *, int);
typedef int (*OnoCipherFinalFn)(void *, unsigned char *, int *);
typedef int (*OnoCipherCtrlFn)(void *, int, int, void *);

typedef struct {
  void *library;
  OnoD2iPubkeyFn d2i_pubkey;
  OnoMdCtxNewFn md_ctx_new;
  OnoMdCtxFreeFn md_ctx_free;
  OnoDigestVerifyInitFn digest_verify_init;
  OnoDigestVerifyFn digest_verify;
  OnoSha256Fn sha256;
  OnoPkeyFreeFn pkey_free;
  OnoCipherCtxNewFn cipher_ctx_new;
  OnoCipherCtxFreeFn cipher_ctx_free;
  OnoAes256GcmFn aes_256_gcm;
  OnoCipherInitFn encrypt_init;
  OnoCipherUpdateFn encrypt_update;
  OnoCipherFinalFn encrypt_final;
  OnoCipherInitFn decrypt_init;
  OnoCipherUpdateFn decrypt_update;
  OnoCipherFinalFn decrypt_final;
  OnoCipherCtrlFn cipher_ctrl;
} OnoCryptoProvider;

static bool ono_crypto_symbol(void *library, const char *name, void *target) {
  void *symbol = dlsym(library, name);
  if (!symbol) return false;
  memcpy(target, &symbol, sizeof symbol);
  return true;
}

static bool ono_crypto_provider_open(OnoCryptoProvider *provider) {
  static const char *candidates[] = {
#if defined(__APPLE__)
    "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
    "/opt/homebrew/lib/libcrypto.3.dylib",
    "/usr/local/opt/openssl@3/lib/libcrypto.3.dylib",
    "/usr/local/lib/libcrypto.3.dylib",
    "libcrypto.3.dylib", "libcrypto.dylib",
#else
    "libcrypto.so.3", "libcrypto.so",
#endif
  };
  memset(provider, 0, sizeof *provider);
  for (size_t i = 0; i < sizeof candidates / sizeof candidates[0]; i++) {
    provider->library = dlopen(candidates[i], RTLD_NOW | RTLD_LOCAL);
    if (provider->library) break;
  }
  if (!provider->library) return false;
#define ONO_LOAD_CRYPTO(field, symbol) \
  if (!ono_crypto_symbol(provider->library, symbol, &provider->field)) goto failed
  ONO_LOAD_CRYPTO(d2i_pubkey, "d2i_PUBKEY");
  ONO_LOAD_CRYPTO(md_ctx_new, "EVP_MD_CTX_new");
  ONO_LOAD_CRYPTO(md_ctx_free, "EVP_MD_CTX_free");
  ONO_LOAD_CRYPTO(digest_verify_init, "EVP_DigestVerifyInit");
  ONO_LOAD_CRYPTO(digest_verify, "EVP_DigestVerify");
  ONO_LOAD_CRYPTO(sha256, "EVP_sha256");
  ONO_LOAD_CRYPTO(pkey_free, "EVP_PKEY_free");
  ONO_LOAD_CRYPTO(cipher_ctx_new, "EVP_CIPHER_CTX_new");
  ONO_LOAD_CRYPTO(cipher_ctx_free, "EVP_CIPHER_CTX_free");
  ONO_LOAD_CRYPTO(aes_256_gcm, "EVP_aes_256_gcm");
  ONO_LOAD_CRYPTO(encrypt_init, "EVP_EncryptInit_ex");
  ONO_LOAD_CRYPTO(encrypt_update, "EVP_EncryptUpdate");
  ONO_LOAD_CRYPTO(encrypt_final, "EVP_EncryptFinal_ex");
  ONO_LOAD_CRYPTO(decrypt_init, "EVP_DecryptInit_ex");
  ONO_LOAD_CRYPTO(decrypt_update, "EVP_DecryptUpdate");
  ONO_LOAD_CRYPTO(decrypt_final, "EVP_DecryptFinal_ex");
  ONO_LOAD_CRYPTO(cipher_ctrl, "EVP_CIPHER_CTX_ctrl");
#undef ONO_LOAD_CRYPTO
  return true;
failed:
  dlclose(provider->library);
  memset(provider, 0, sizeof *provider);
  return false;
}

/* OpenSSL's public EVP AEAD control identifiers. Keeping the cipher behind
 * this tiny, fixed AES-256-GCM boundary avoids making OpenSSL headers or raw
 * algorithm selection part of Ono's runtime ABI. */
#define ONO_EVP_CTRL_AEAD_SET_IVLEN 0x9
#define ONO_EVP_CTRL_AEAD_GET_TAG 0x10
#define ONO_EVP_CTRL_AEAD_SET_TAG 0x11
#define ONO_GCM_KEY_BYTES 32
#define ONO_GCM_NONCE_BYTES 12
#define ONO_GCM_TAG_BYTES 16
#define ONO_CRYPTO_MAX_BYTES (64 * 1024 * 1024)

static bool ono_crypto_aead_lengths(OnoVal key, OnoVal nonce, OnoVal payload,
                                    OnoVal associated_data, bool opening) {
  int64_t payload_length = ono_string_len(payload);
  int64_t maximum_payload = opening
    ? (int64_t)ONO_CRYPTO_MAX_BYTES + ONO_GCM_TAG_BYTES
    : (int64_t)ONO_CRYPTO_MAX_BYTES;
  return ono_string_len(key) == ONO_GCM_KEY_BYTES
    && ono_string_len(nonce) == ONO_GCM_NONCE_BYTES
    && payload_length >= (opening ? ONO_GCM_TAG_BYTES : 0)
    && payload_length <= maximum_payload
    && ono_string_len(associated_data) >= 0
    && ono_string_len(associated_data) <= ONO_CRYPTO_MAX_BYTES;
}

OnoVal ono_crypto_aes_256_gcm_seal(OnoVal key, OnoVal nonce,
                                   OnoVal plaintext, OnoVal associated_data) {
  if (!ono_crypto_aead_lengths(key, nonce, plaintext, associated_data, false)) {
    return ono_crypto_error("crypto.aes256GcmSeal: invalid key, nonce, or bounded input length");
  }
  OnoCryptoProvider provider;
  if (!ono_crypto_provider_open(&provider)) {
    return ono_crypto_error("crypto.aes256GcmSeal: OpenSSL libcrypto 3 is unavailable");
  }
  void *context = provider.cipher_ctx_new();
  int64_t plaintext_length = ono_string_len(plaintext);
  int64_t aad_length = ono_string_len(associated_data);
  size_t output_capacity = (size_t)plaintext_length + ONO_GCM_TAG_BYTES;
  unsigned char *output = malloc(output_capacity == 0 ? 1 : output_capacity);
  if (!context || !output) {
    if (context) provider.cipher_ctx_free(context);
    free(output);
    dlclose(provider.library);
    return ono_crypto_error("crypto.aes256GcmSeal: out of memory");
  }
  int aad_written = 0, ciphertext_written = 0, final_written = 0;
  bool ok = provider.encrypt_init(context, provider.aes_256_gcm(), NULL, NULL, NULL) == 1
    && provider.cipher_ctrl(context, ONO_EVP_CTRL_AEAD_SET_IVLEN,
                            ONO_GCM_NONCE_BYTES, NULL) == 1
    && provider.encrypt_init(
      context, NULL, NULL,
      (const unsigned char *)ono_as_cstr(key),
      (const unsigned char *)ono_as_cstr(nonce)) == 1
    && provider.encrypt_update(
      context, NULL, &aad_written,
      (const unsigned char *)ono_as_cstr(associated_data), (int)aad_length) == 1
    && provider.encrypt_update(
      context, output, &ciphertext_written,
      (const unsigned char *)ono_as_cstr(plaintext), (int)plaintext_length) == 1
    && provider.encrypt_final(context, output + ciphertext_written,
                              &final_written) == 1;
  int ciphertext_length = ciphertext_written + final_written;
  if (ok && ciphertext_length == plaintext_length) {
    ok = provider.cipher_ctrl(
      context, ONO_EVP_CTRL_AEAD_GET_TAG, ONO_GCM_TAG_BYTES,
      output + ciphertext_length) == 1;
  } else {
    ok = false;
  }
  OnoVal result = ok
    ? ono_v_ok(ono_v_str((const char *)output,
                         ciphertext_length + ONO_GCM_TAG_BYTES))
    : ono_crypto_error("crypto.aes256GcmSeal: encryption failed");
  provider.cipher_ctx_free(context);
  free(output);
  dlclose(provider.library);
  return result;
}

OnoVal ono_crypto_aes_256_gcm_open(OnoVal key, OnoVal nonce,
                                   OnoVal sealed, OnoVal associated_data) {
  if (!ono_crypto_aead_lengths(key, nonce, sealed, associated_data, true)) {
    return ono_crypto_error("crypto.aes256GcmOpen: invalid key, nonce, or bounded input length");
  }
  OnoCryptoProvider provider;
  if (!ono_crypto_provider_open(&provider)) {
    return ono_crypto_error("crypto.aes256GcmOpen: OpenSSL libcrypto 3 is unavailable");
  }
  void *context = provider.cipher_ctx_new();
  int64_t sealed_length = ono_string_len(sealed);
  int ciphertext_length = (int)(sealed_length - ONO_GCM_TAG_BYTES);
  int64_t aad_length = ono_string_len(associated_data);
  unsigned char *output = malloc(ciphertext_length == 0 ? 1 : (size_t)ciphertext_length);
  if (!context || !output) {
    if (context) provider.cipher_ctx_free(context);
    free(output);
    dlclose(provider.library);
    return ono_crypto_error("crypto.aes256GcmOpen: out of memory");
  }
  const unsigned char *sealed_bytes = (const unsigned char *)ono_as_cstr(sealed);
  int aad_written = 0, plaintext_written = 0, final_written = 0;
  bool ok = provider.decrypt_init(context, provider.aes_256_gcm(), NULL, NULL, NULL) == 1
    && provider.cipher_ctrl(context, ONO_EVP_CTRL_AEAD_SET_IVLEN,
                            ONO_GCM_NONCE_BYTES, NULL) == 1
    && provider.decrypt_init(
      context, NULL, NULL,
      (const unsigned char *)ono_as_cstr(key),
      (const unsigned char *)ono_as_cstr(nonce)) == 1
    && provider.decrypt_update(
      context, NULL, &aad_written,
      (const unsigned char *)ono_as_cstr(associated_data), (int)aad_length) == 1
    && provider.decrypt_update(context, output, &plaintext_written,
                               sealed_bytes, ciphertext_length) == 1
    && provider.cipher_ctrl(
      context, ONO_EVP_CTRL_AEAD_SET_TAG, ONO_GCM_TAG_BYTES,
      (void *)(sealed_bytes + ciphertext_length)) == 1
    && provider.decrypt_final(context, output + plaintext_written,
                              &final_written) == 1;
  int plaintext_length = plaintext_written + final_written;
  if (plaintext_length != ciphertext_length) ok = false;
  OnoVal result = ok
    ? ono_v_ok(ono_v_str((const char *)output, plaintext_length))
    : ono_crypto_error("crypto.aes256GcmOpen: authentication failed");
  provider.cipher_ctx_free(context);
  free(output);
  dlclose(provider.library);
  return result;
}

static size_t ono_der_integer(const unsigned char *raw, unsigned char *output) {
  size_t first = 0;
  while (first < 31 && raw[first] == 0) first++;
  size_t length = 32 - first;
  bool pad = (raw[first] & 0x80u) != 0;
  output[0] = 0x02;
  output[1] = (unsigned char)(length + (pad ? 1 : 0));
  size_t at = 2;
  if (pad) output[at++] = 0;
  memcpy(output + at, raw + first, length);
  return at + length;
}

static size_t ono_ecdsa_raw_to_der(const unsigned char *raw,
                                   unsigned char output[72]) {
  unsigned char integers[70];
  size_t r_length = ono_der_integer(raw, integers);
  size_t s_length = ono_der_integer(raw + 32, integers + r_length);
  size_t contents = r_length + s_length;
  output[0] = 0x30;
  output[1] = (unsigned char)contents;
  memcpy(output + 2, integers, contents);
  return contents + 2;
}

OnoVal ono_crypto_verify_signature(OnoVal algorithm_value, OnoVal spki_value,
                                   OnoVal message_value, OnoVal signature_value) {
  const char *algorithm = ono_as_cstr(algorithm_value);
  const unsigned char *spki = (const unsigned char *)ono_as_cstr(spki_value);
  const unsigned char *message = (const unsigned char *)ono_as_cstr(message_value);
  const unsigned char *signature = (const unsigned char *)ono_as_cstr(signature_value);
  int64_t spki_length = ono_string_len(spki_value);
  int64_t message_length = ono_string_len(message_value);
  int64_t signature_length = ono_string_len(signature_value);
  bool ed25519 = strcmp(algorithm, "ed25519") == 0;
  bool p256 = strcmp(algorithm, "ecdsa-p256-sha256") == 0;
  if (!ed25519 && !p256) return ono_crypto_error("crypto.verifySignature: unsupported algorithm");
  if ((ed25519 && (spki_length != 44 || signature_length != 64)) ||
      (p256 && (spki_length != 91 || signature_length < 8 || signature_length > 80))) {
    return ono_crypto_error("crypto.verifySignature: malformed key or signature length");
  }
  if (message_length < 0 || message_length > 64 * 1024 * 1024) {
    return ono_crypto_error("crypto.verifySignature: message exceeds 64 MiB");
  }
  OnoCryptoProvider provider;
  if (!ono_crypto_provider_open(&provider)) {
    return ono_crypto_error("crypto.verifySignature: OpenSSL libcrypto 3 is unavailable");
  }
  const unsigned char *cursor = spki;
  void *public_key = provider.d2i_pubkey(NULL, &cursor, (long)spki_length);
  if (!public_key || cursor != spki + spki_length) {
    if (public_key) provider.pkey_free(public_key);
    dlclose(provider.library);
    return ono_crypto_error("crypto.verifySignature: invalid SubjectPublicKeyInfo");
  }
  void *context = provider.md_ctx_new();
  if (!context) {
    provider.pkey_free(public_key);
    dlclose(provider.library);
    return ono_crypto_error("crypto.verifySignature: cannot allocate verification context");
  }
  const void *digest = p256 ? provider.sha256() : NULL;
  int initialized = provider.digest_verify_init(context, NULL, digest, NULL, public_key);
  unsigned char der_signature[72];
  if (p256 && signature_length == 64) {
    signature_length = (int64_t)ono_ecdsa_raw_to_der(signature, der_signature);
    signature = der_signature;
  }
  int verified = initialized == 1
    ? provider.digest_verify(context, signature, (size_t)signature_length,
                             message, (size_t)message_length)
    : -1;
  provider.md_ctx_free(context);
  provider.pkey_free(public_key);
  dlclose(provider.library);
  if (initialized != 1 || verified < 0) {
    return ono_crypto_error("crypto.verifySignature: crypto provider rejected the input");
  }
  return ono_v_ok(ono_v_bool(verified == 1));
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

OnoVal ono_bytes_concat_all(OnoVal chunks) {
  int64_t count = ono_list_len(chunks);
  size_t total = 0;
  for (int64_t index = 0; index < count; index++) {
    OnoVal chunk = ono_list_get(chunks, index);
    if (chunk.tag != ONO_TAG_STR) {
      ono_panic("bytes.concatAll expects Bytes chunks");
    }
    size_t length = (size_t)ono_string_len(chunk);
    if (length > (size_t)INT64_MAX - total) {
      ono_panic("bytes.concatAll length overflow");
    }
    total += length;
  }
  if (total == 0) return ono_bytes_empty();
  OnoStr *result = ono_string_new(ONO_STR_FLAT, total);
  result->flat = ono_heap_malloc(total + 1);
  ono_string_flat_bytes += total + 1;
  size_t offset = 0;
  for (int64_t index = 0; index < count; index++) {
    OnoVal chunk = ono_list_get(chunks, index);
    size_t length = (size_t)ono_string_len(chunk);
    if (length > 0) {
      memcpy(result->flat + offset, ono_as_cstr(chunk), length);
      offset += length;
    }
  }
  result->flat[total] = '\0';
  return ono_string_value(result);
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

OnoVal ono_bytes_index_of(OnoVal bytes, OnoVal needle, OnoVal from) {
  const unsigned char *haystack = (const unsigned char *)ono_as_cstr(bytes);
  const unsigned char *wanted = (const unsigned char *)ono_as_cstr(needle);
  int64_t haystack_length = ono_string_len(bytes);
  int64_t wanted_length = ono_string_len(needle);
  int64_t start = ono_as_int(from);
  if (start < 0) start = 0;
  if (start > haystack_length) return ono_v_none();
  if (wanted_length == 0) return ono_v_some(ono_v_int(start));
  if (wanted_length > haystack_length - start) return ono_v_none();
  if (wanted_length == 1) {
    const unsigned char *found = memchr(haystack + start, wanted[0],
                                        (size_t)(haystack_length - start));
    return found ? ono_v_some(ono_v_int((int64_t)(found - haystack)))
                 : ono_v_none();
  }
  size_t skip[256];
  for (size_t byte = 0; byte < 256; byte++) skip[byte] = (size_t)wanted_length;
  for (int64_t index = 0; index < wanted_length - 1; index++) {
    skip[wanted[index]] = (size_t)(wanted_length - 1 - index);
  }
  int64_t index = start;
  int64_t final = haystack_length - wanted_length;
  while (index <= final) {
    int64_t offset = wanted_length - 1;
    while (haystack[index + offset] == wanted[offset]) {
      if (offset == 0) return ono_v_some(ono_v_int(index));
      offset--;
    }
    index += (int64_t)skip[haystack[index + wanted_length - 1]];
  }
  return ono_v_none();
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
  return ono_v_ok(ono_v_int((int64_t)(int32_t)value));
}

OnoVal ono_bytes_read_i16_be(OnoVal bytes, OnoVal at) {
  int64_t index = ono_as_int(at);
  int64_t length = ono_string_len(bytes);
  if (index < 0 || index > length - 2) return ono_bytes_out_of_range();
  const unsigned char *data = (const unsigned char *)ono_as_cstr(bytes) + index;
  uint16_t value = ((uint16_t)data[0] << 8) | data[1];
  return ono_v_ok(ono_v_int((int64_t)(int16_t)value));
}

OnoVal ono_bytes_read_u8(OnoVal bytes, OnoVal at) {
  int64_t index = ono_as_int(at);
  int64_t length = ono_string_len(bytes);
  if (index < 0 || index >= length) return ono_bytes_out_of_range();
  const unsigned char *data = (const unsigned char *)ono_as_cstr(bytes);
  return ono_v_ok(ono_v_int(data[index]));
}

/* ── Dict: insertion-ordered Entry records under the opaque Dict wrapper ── */
static OnoVal dict_entries(OnoVal d) {
  if (d.tag != ONO_TAG_REC && d.tag != ONO_TAG_ADT) return ono_v_list(NULL, 0);
  return ono_field(d, "entries");
}

static OnoVal ono_dict_wrap(OnoVal entries) {
  const char *keys[1] = {"entries"};
  OnoVal vals[1] = {entries};
  return ono_v_rec("Dict", keys, vals, 1);
}

OnoVal ono_dict_empty(void) { return ono_dict_wrap(ono_v_list(NULL, 0)); }

OnoVal ono_dict_entry(OnoVal key, OnoVal value) {
  const char *keys[2] = {"key", "value"};
  OnoVal values[2] = {key, value};
  return ono_v_rec("Entry", keys, values, 2);
}

/* Duplicate keys are an invalid value, matching the source/web contract. */
OnoVal ono_dict_from(OnoVal entries) {
  int64_t n = ono_list_len(entries);
  for (int64_t i = 0; i < n; i++) {
    OnoVal key = ono_field(ono_list_get(entries, i), "key");
    for (int64_t j = 0; j < i; j++) {
      OnoVal prior = ono_field(ono_list_get(entries, j), "key");
      if (ono_as_bool(ono_rt_eq(prior, key))) {
        ono_panic("dict.from: duplicate key");
      }
    }
  }
  return ono_dict_wrap(entries);
}

OnoVal ono_dict_insert(OnoVal d, OnoVal key, OnoVal val) {
  OnoVal ents = dict_entries(d);
  int64_t n = ono_list_len(ents);
  int64_t found = -1;
  for (int64_t i = 0; i < n; i++) {
    OnoVal entry = ono_list_get(ents, i);
    if (ono_as_bool(ono_rt_eq(ono_field(entry, "key"), key))) {
      if (ono_as_bool(ono_rt_eq(ono_field(entry, "value"), val))) return d;
      found = i;
      break;
    }
  }

  if (n == INT64_MAX && found < 0) ono_panic("dict length overflow");
  int64_t next_length = found < 0 ? n + 1 : n;
  OnoVal *items = malloc(sizeof(OnoVal) * (size_t)next_length);
  if (next_length > 0 && !items) abort();
  for (int64_t i = 0; i < n; i++) items[i] = ono_list_get(ents, i);
  OnoVal replacement = ono_dict_entry(key, val);
  if (found < 0) items[n] = replacement;
  else items[found] = replacement;
  OnoVal next = ono_v_list(items, next_length);
  free(items);
  return ono_dict_wrap(next);
}

OnoVal ono_dict_remove(OnoVal d, OnoVal key) {
  OnoVal entries = dict_entries(d);
  int64_t n = ono_list_len(entries);
  int64_t found = -1;
  for (int64_t i = 0; i < n; i++) {
    OnoVal entry = ono_list_get(entries, i);
    if (ono_as_bool(ono_rt_eq(ono_field(entry, "key"), key))) {
      found = i;
      break;
    }
  }
  if (found < 0) return d;
  OnoVal *items = malloc(sizeof(OnoVal) * (size_t)(n - 1));
  if (n > 1 && !items) abort();
  int64_t out = 0;
  for (int64_t i = 0; i < n; i++) {
    if (i != found) items[out++] = ono_list_get(entries, i);
  }
  OnoVal next = ono_v_list(items, n - 1);
  free(items);
  return ono_dict_wrap(next);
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

OnoVal ono_dict_map(OnoVal d, OnoVal transform) {
  OnoVal entries = dict_entries(d);
  int64_t n = ono_list_len(entries);
  OnoVal *items = malloc(sizeof(OnoVal) * (size_t)n);
  if (n > 0 && !items) abort();
  for (int64_t i = 0; i < n; i++) {
    OnoVal entry = ono_list_get(entries, i);
    OnoVal key = ono_field(entry, "key");
    OnoVal value = ono_apply2(transform, key, ono_field(entry, "value"));
    items[i] = ono_dict_entry(key, value);
  }
  OnoVal mapped = ono_v_list(items, n);
  free(items);
  return ono_dict_wrap(mapped);
}

OnoVal ono_dict_has(OnoVal d, OnoVal key) {
  return ono_v_bool(ono_option_is_some(ono_dict_get(d, key)));
}

OnoVal ono_dict_length(OnoVal d) {
  return ono_v_ok(ono_v_int(ono_list_len(dict_entries(d))));
}

OnoVal ono_dict_filter(OnoVal d, OnoVal predicate) {
  OnoVal entries = dict_entries(d);
  int64_t n = ono_list_len(entries);
  OnoVal *items = malloc(sizeof(OnoVal) * (size_t)n);
  if (n > 0 && !items) abort();
  int64_t kept = 0;
  for (int64_t i = 0; i < n; i++) {
    OnoVal entry = ono_list_get(entries, i);
    OnoVal decision = ono_apply1(predicate, ono_field(entry, "value"));
    if (ono_is_tag(decision, "Keep")) items[kept++] = entry;
    else if (!ono_is_tag(decision, "Drop")) {
      free(items);
      ono_panic("dict.filter predicate must return Keep or Drop");
    }
  }
  if (kept == n) {
    free(items);
    return d;
  }
  OnoVal filtered = ono_v_list(items, kept);
  free(items);
  return ono_dict_wrap(filtered);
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
    int written = ono_format_finite_float(f, number);
    if (written < 0) return false;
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
    /* A JSON object is allowed to have a field named `entries`. Only the
     * nominal Dict wrapper may use the entry-pair encoding; field-shape
     * detection corrupts ordinary objects such as {"entries": []}. */
    bool is_dict = record && record->schema->name &&
        strcmp(record->schema->name, "Dict") == 0;
    OnoVal entries = is_dict ? ono_field(value, "entries") : ono_v_unit();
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
OnoVal ono_json_float(OnoVal n) {
  if (n.tag != ONO_TAG_FLOAT) ono_panic("json.float: expected Float");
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

OnoVal ono_json_as_float(OnoVal value) {
  if (value.tag == ONO_TAG_FLOAT) return ono_v_some(value);
  if (value.tag == ONO_TAG_INT) return ono_v_some(ono_v_float((double)(int64_t)value.payload));
  return ono_v_none();
}

OnoVal ono_json_as_bool(OnoVal value) {
  return value.tag == ONO_TAG_BOOL ? ono_v_some(value) : ono_v_none();
}

OnoVal ono_json_as_list(OnoVal value) {
  return ono_val_is_list(value) ? ono_v_some(value) : ono_v_none();
}

OnoVal ono_json_as_object(OnoVal value) {
  if (value.tag != ONO_TAG_REC && value.tag != ONO_TAG_ADT) {
    return ono_v_none();
  }
  OnoRec *record = (OnoRec *)(uintptr_t)value.payload;
  if (!record || !record->schema) return ono_v_none();
  int64_t count = record->schema->n;
  OnoVal *entries = NULL;
  if (count > 0) {
    if ((uint64_t)count > SIZE_MAX / sizeof(OnoVal)) {
      ono_panic("json.asObject: object is too large");
    }
    entries = malloc((size_t)count * sizeof(OnoVal));
    if (!entries) ono_panic("json.asObject workspace allocation failed");
  }
  const char *entry_keys[2] = {"key", "value"};
  for (int64_t i = 0; i < count; i++) {
    const char *key = record->schema->keys[i];
    OnoVal entry_values[2] = {
      ono_v_str(key ? key : "", (int64_t)strlen(key ? key : "")),
      record->vals[i],
    };
    entries[i] = ono_v_rec("Entry", entry_keys, entry_values, 2);
  }
  OnoVal list = ono_v_list(entries, count);
  free(entries);
  return ono_v_some(ono_dict_from(list));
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
