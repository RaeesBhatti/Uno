#ifndef UNO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_FLOAT_H
#define UNO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_FLOAT_H

#include <stdint.h>

typedef double uno_test_float_result;

static inline uno_test_float_result uno_test_float_failure(int64_t mode) {
  return mode == 0 ? 1.0 : -1.0;
}

#endif
