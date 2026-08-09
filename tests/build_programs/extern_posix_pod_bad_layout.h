#ifndef ONO_TEST_EXTERN_POSIX_POD_BAD_LAYOUT_H
#define ONO_TEST_EXTERN_POSIX_POD_BAD_LAYOUT_H

#include <stdint.h>

struct ono_test_oversized_status {
  int64_t value;
  int64_t reserved[7];
};

static inline int ono_test_oversized(
    int64_t descriptor,
    struct ono_test_oversized_status *output) {
  (void)descriptor;
  output->value = 1;
  return 0;
}

#endif
