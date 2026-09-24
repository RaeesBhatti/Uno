#ifndef UNO_TEST_EXTERN_POSIX_POD_UNSIGNED_H
#define UNO_TEST_EXTERN_POSIX_POD_UNSIGNED_H

#include <stdint.h>

struct uno_test_unsigned_status {
  uint64_t value;
};

static inline int uno_test_unsigned(
    int64_t descriptor,
    struct uno_test_unsigned_status *output) {
  (void)descriptor;
  output->value = UINT64_MAX;
  return 0;
}

#endif
