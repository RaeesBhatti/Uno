#ifndef ONO_TEST_EXTERN_POSIX_DECLARATIONS_H
#define ONO_TEST_EXTERN_POSIX_DECLARATIONS_H

#include <stdbool.h>
#include <stdint.h>

typedef uint64_t ono_test_token;
typedef uintptr_t ono_test_handle;

static const ono_test_token ONO_TEST_TOKEN = UINT64_C(0xfedcba9876543210);
#define ONO_TEST_OFFSET INT64_C(2)
#define ONO_TEST_ENABLED 1

static inline bool ono_test_token_matches(ono_test_token token) {
  return token == ONO_TEST_TOKEN;
}

static inline ono_test_handle ono_test_open(int64_t seed) {
  return (ono_test_handle)(uint64_t)(seed + 0x1000);
}

static inline int64_t ono_test_close(ono_test_handle handle) {
  return (int64_t)(uint64_t)(handle - 0x1000) + ONO_TEST_OFFSET;
}

#endif
