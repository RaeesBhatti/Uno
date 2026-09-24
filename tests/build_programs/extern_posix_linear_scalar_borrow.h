#ifndef UNO_TEST_EXTERN_POSIX_LINEAR_SCALAR_BORROW_H
#define UNO_TEST_EXTERN_POSIX_LINEAR_SCALAR_BORROW_H

#include <stdint.h>

static inline int uno_test_descriptor_open(void) { return 41; }

static inline int64_t uno_test_descriptor_observe(int descriptor) {
  return (int64_t)descriptor;
}

static inline int64_t uno_test_descriptor_close(int descriptor) {
  return (int64_t)descriptor + 1;
}

#endif
