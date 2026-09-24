#ifndef UNO_TEST_EXTERN_POSIX_BORROWED_H
#define UNO_TEST_EXTERN_POSIX_BORROWED_H

#include <errno.h>
#include <stdint.h>
#include <sys/types.h>

#define UNO_TEST_BAD_DESCRIPTOR (-1)

static inline ssize_t uno_test_fail_bytes(int descriptor,
                                          const void *contents,
                                          size_t length) {
  (void)descriptor;
  (void)contents;
  (void)length;
  errno = EACCES;
  return -1;
}

static inline int64_t uno_test_cstring_length(const char *value) {
  int64_t length = 0;
  while (value[length] != '\0') length++;
  return length;
}

#endif
