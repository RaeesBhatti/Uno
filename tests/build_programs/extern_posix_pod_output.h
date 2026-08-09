#ifndef ONO_TEST_EXTERN_POSIX_POD_OUTPUT_H
#define ONO_TEST_EXTERN_POSIX_POD_OUTPUT_H

#include <errno.h>
#include <stdint.h>

struct ono_test_file_status {
  int64_t mode;
  int64_t size;
};

struct ono_test_switch_status {
  int enabled;
};

#define ONO_TEST_IS_REGULAR(mode) ((mode) == INT64_C(8))

static inline int ono_test_inspect_file(
    int64_t descriptor,
    struct ono_test_file_status *output) {
  if (descriptor != 40) {
    errno = EBADF;
    return -1;
  }
  output->mode = 8;
  output->size = 42;
  return 0;
}

static inline int ono_test_default_status(
    struct ono_test_switch_status *output) {
  output->enabled = 7;
  return 0;
}

#endif
