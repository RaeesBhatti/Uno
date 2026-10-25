#ifndef UNO_TEST_MODULE_GLOBAL_REFERENCES_HOST_H
#define UNO_TEST_MODULE_GLOBAL_REFERENCES_HOST_H

#include <stdint.h>

/* Uno `Int` is exactly C `int64_t` (docs/extern.md). `llabs` takes
   `long long`, which is a distinct C type from `int64_t` on LP64 Linux. */
static inline int64_t uno_test_magnitude(int64_t value) {
  return value < 0 ? -value : value;
}

#endif
