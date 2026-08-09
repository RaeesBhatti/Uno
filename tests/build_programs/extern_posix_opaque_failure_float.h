#ifndef ONO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_FLOAT_H
#define ONO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_FLOAT_H

#include <stdint.h>

typedef double ono_test_float_result;

static inline ono_test_float_result ono_test_float_failure(int64_t mode) {
  return mode == 0 ? 1.0 : -1.0;
}

#endif
