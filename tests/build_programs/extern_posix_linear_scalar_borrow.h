#ifndef ONO_TEST_EXTERN_POSIX_LINEAR_SCALAR_BORROW_H
#define ONO_TEST_EXTERN_POSIX_LINEAR_SCALAR_BORROW_H

#include <stdint.h>

static inline int ono_test_descriptor_open(void) { return 41; }

static inline int64_t ono_test_descriptor_observe(int descriptor) {
  return (int64_t)descriptor;
}

static inline int64_t ono_test_descriptor_close(int descriptor) {
  return (int64_t)descriptor + 1;
}

#endif
