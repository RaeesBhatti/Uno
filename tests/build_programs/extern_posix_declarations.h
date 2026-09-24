#ifndef UNO_TEST_EXTERN_POSIX_DECLARATIONS_H
#define UNO_TEST_EXTERN_POSIX_DECLARATIONS_H

#include <stdbool.h>
#include <stdint.h>

typedef uint64_t uno_test_token;
typedef uintptr_t uno_test_handle;

static const uno_test_token UNO_TEST_TOKEN = UINT64_C(0xfedcba9876543210);
#define UNO_TEST_OFFSET INT64_C(2)
#define UNO_TEST_ENABLED 1

static inline bool uno_test_token_matches(uno_test_token token) {
  return token == UNO_TEST_TOKEN;
}

static inline uno_test_handle uno_test_open(int64_t seed) {
  return (uno_test_handle)(uint64_t)(seed + 0x1000);
}

static inline int64_t uno_test_close(uno_test_handle handle) {
  return (int64_t)(uint64_t)(handle - 0x1000) + UNO_TEST_OFFSET;
}

#endif
