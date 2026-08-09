#ifndef ONO_TEST_EXTERN_POSIX_BORROWED_SHORT_WRITE_H
#define ONO_TEST_EXTERN_POSIX_BORROWED_SHORT_WRITE_H

#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define ONO_TEST_SHORT_WRITE_DESCRIPTOR 7

static size_t ono_test_short_write_offset = 0;

static ssize_t ono_test_short_write(int descriptor, const void *contents,
                                    size_t length) {
  if (descriptor != ONO_TEST_SHORT_WRITE_DESCRIPTOR || !contents || length == 0) {
    errno = EINVAL;
    return -1;
  }
  size_t count = length < 4093 ? length : 4093;
  const unsigned char *bytes = contents;
  for (size_t index = 0; index < count; index++) {
    if (bytes[index] != (unsigned char)((ono_test_short_write_offset + index) & 3u)) {
      errno = EILSEQ;
      return -1;
    }
  }
  ono_test_short_write_offset += count;
  return (ssize_t)count;
}

static int64_t ono_test_short_write_total(int64_t unused) {
  (void)unused;
  return (int64_t)ono_test_short_write_offset;
}

#endif
