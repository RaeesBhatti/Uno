#ifndef UNO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_POINTER_H
#define UNO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_POINTER_H

#include <stdint.h>

typedef void *uno_test_pointer_result;

static inline uno_test_pointer_result uno_test_pointer_failure(int64_t mode) {
  return mode == 0 ? (void *)(uintptr_t)1 : (void *)(intptr_t)-1;
}

#endif
