#ifndef ONO_TEST_EXTERN_POSIX_SHARED_DESCRIPTOR_H
#define ONO_TEST_EXTERN_POSIX_SHARED_DESCRIPTOR_H

#include <stdint.h>
#include <unistd.h>

static inline int ono_test_descriptor_open(int64_t unused) {
  (void)unused;
  return dup(STDIN_FILENO);
}

static inline int64_t ono_test_descriptor_close(int descriptor) {
  return (int64_t)close(descriptor);
}

#endif
