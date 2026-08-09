#ifndef ONO_TEST_EXTERN_FUNCTION_POINTER_CALLBACK_HOST_H
#define ONO_TEST_EXTERN_FUNCTION_POINTER_CALLBACK_HOST_H

#include <stddef.h>
#include <string.h>

typedef int (*ono_test_unary_function)(int);
typedef int (*ono_test_buffer_function)(const void *, size_t);

static inline __attribute__((unused)) int ono_test_double(int value) {
  return value * 2;
}

static inline __attribute__((unused)) void *ono_test_unary_symbol(void) {
  ono_test_unary_function function = &ono_test_double;
  void *symbol = 0;
  _Static_assert(sizeof symbol == sizeof function,
                 "test platform function pointer must fit dlsym-style storage");
  memcpy(&symbol, &function, sizeof symbol);
  return symbol;
}

static inline __attribute__((unused)) int ono_test_buffer(
    const void *contents,
    size_t length) {
  const unsigned char *bytes = (const unsigned char *)contents;
  return length == 3 && bytes && bytes[0] == 'a' ? 43 : 0;
}

static inline __attribute__((unused)) void *ono_test_buffer_symbol(void) {
  ono_test_buffer_function function = &ono_test_buffer;
  void *symbol = 0;
  _Static_assert(sizeof symbol == sizeof function,
                 "test platform function pointer must fit dlsym-style storage");
  memcpy(&symbol, &function, sizeof symbol);
  return symbol;
}

static inline __attribute__((unused)) int ono_test_invoke_callback(
    ono_test_unary_function callback,
    int value) {
  return callback(value);
}

#endif
