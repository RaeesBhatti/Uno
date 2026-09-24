#ifndef UNO_TEST_EXTERN_POSIX_POD_OUTPUT_H
#define UNO_TEST_EXTERN_POSIX_POD_OUTPUT_H

#include <errno.h>
#include <stdint.h>

struct uno_test_file_status {
  int64_t mode;
  int64_t size;
};

struct uno_test_switch_status {
  int enabled;
};

#define UNO_TEST_IS_REGULAR(mode) ((mode) == INT64_C(8))

static inline int uno_test_inspect_file(
    int64_t descriptor,
    struct uno_test_file_status *output) {
  if (descriptor != 40) {
    errno = EBADF;
    return -1;
  }
  output->mode = 8;
  output->size = 42;
  return 0;
}

static inline int uno_test_default_status(
    struct uno_test_switch_status *output) {
  output->enabled = 7;
  return 0;
}

#endif
