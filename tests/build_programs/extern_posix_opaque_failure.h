#ifndef UNO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_H
#define UNO_TEST_EXTERN_POSIX_OPAQUE_FAILURE_H

#include <errno.h>
#include <stdint.h>

typedef int64_t uno_test_descriptor;
typedef intptr_t uno_test_linear_handle;

static inline uno_test_descriptor uno_test_acquire_descriptor(int64_t mode) {
  if (mode == 0) return 40;
  errno = EACCES;
  return -2;
}

static inline int64_t uno_test_descriptor_value(uno_test_descriptor descriptor) {
  return descriptor;
}

static inline uno_test_linear_handle uno_test_open_handle(int64_t mode) {
  if (mode == 0) return 2;
  errno = ENOENT;
  return -1;
}

static inline int64_t uno_test_close_handle(uno_test_linear_handle handle) {
  return (int64_t)handle + 40;
}

#endif
