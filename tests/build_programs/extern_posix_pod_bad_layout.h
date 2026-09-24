#ifndef UNO_TEST_EXTERN_POSIX_POD_BAD_LAYOUT_H
#define UNO_TEST_EXTERN_POSIX_POD_BAD_LAYOUT_H

#include <stdint.h>

struct uno_test_oversized_status {
  int64_t value;
  int64_t reserved[7];
};

static inline int uno_test_oversized(
    int64_t descriptor,
    struct uno_test_oversized_status *output) {
  (void)descriptor;
  output->value = 1;
  return 0;
}

#endif
