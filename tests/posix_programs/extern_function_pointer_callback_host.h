#ifndef UNO_TEST_EXTERN_FUNCTION_POINTER_CALLBACK_HOST_H
#define UNO_TEST_EXTERN_FUNCTION_POINTER_CALLBACK_HOST_H

#include <stddef.h>
#include <string.h>

typedef int (*uno_test_unary_function)(int);
typedef int (*uno_test_buffer_function)(const void *, size_t);

static inline __attribute__((unused)) int uno_test_double(int value) {
  return value * 2;
}

static inline __attribute__((unused)) void *uno_test_unary_symbol(void) {
  uno_test_unary_function function = &uno_test_double;
  void *symbol = 0;
  _Static_assert(sizeof symbol == sizeof function,
                 "test platform function pointer must fit dlsym-style storage");
  memcpy(&symbol, &function, sizeof symbol);
  return symbol;
}

static inline __attribute__((unused)) int uno_test_buffer(
    const void *contents,
    size_t length) {
  const unsigned char *bytes = (const unsigned char *)contents;
  return length == 3 && bytes && bytes[0] == 'a' ? 43 : 0;
}

static inline __attribute__((unused)) void *uno_test_buffer_symbol(void) {
  uno_test_buffer_function function = &uno_test_buffer;
  void *symbol = 0;
  _Static_assert(sizeof symbol == sizeof function,
                 "test platform function pointer must fit dlsym-style storage");
  memcpy(&symbol, &function, sizeof symbol);
  return symbol;
}

static inline __attribute__((unused)) int uno_test_invoke_callback(
    uno_test_unary_function callback,
    int value) {
  return callback(value);
}

#endif
