#ifndef ONO_TEST_EXTERN_POSIX_RAW_BORROW_H
#define ONO_TEST_EXTERN_POSIX_RAW_BORROW_H

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/types.h>

#define ONO_TEST_NULL_STORAGE ((void *)0)

static int ono_test_raw_borrow_marker = 0;

static inline void *ono_test_raw_allocate(size_t capacity) {
  return malloc(capacity);
}

static inline ssize_t ono_test_raw_fill(void *destination, size_t capacity) {
  uint8_t *bytes = (uint8_t *)destination;
  for (size_t index = 0; index < capacity; index++) {
    bytes[index] = (uint8_t)(index + 1);
  }
  ono_test_raw_borrow_marker = 17;
  return (ssize_t)capacity;
}

static inline int64_t ono_test_raw_sum(void *storage, size_t length) {
  const uint8_t *bytes = (const uint8_t *)storage;
  int64_t total = 0;
  for (size_t index = 0; index < length; index++) total += bytes[index];
  return total;
}

static inline void ono_test_raw_release(void *storage) { free(storage); }

#endif
