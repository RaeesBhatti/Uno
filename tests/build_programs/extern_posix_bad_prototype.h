#ifndef UNO_TEST_EXTERN_POSIX_BAD_PROTOTYPE_H
#define UNO_TEST_EXTERN_POSIX_BAD_PROTOTYPE_H

#include <stdint.h>

static inline int32_t uno_test_wrong_width(int32_t value) {
  return value;
}

#endif
