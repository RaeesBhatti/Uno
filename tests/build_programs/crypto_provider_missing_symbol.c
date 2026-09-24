#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>

static int uno_test_symbol_error = 0;

static void *uno_test_dlsym(void *library, const char *name) {
  (void)library;
  (void)name;
  uno_test_symbol_error = 1;
  return NULL;
}

static char *uno_test_dlerror(void) {
  if (uno_test_symbol_error) {
    uno_test_symbol_error = 0;
    return "forced missing crypto symbol";
  }
  return NULL;
}

#if defined(__APPLE__)
#define UNO_TEST_INTERPOSE(replacement, replacee) \
  __attribute__((used)) static const struct {      \
    const void *replacement_address;               \
    const void *replaced_address;                   \
  } uno_test_interpose_##replacee                   \
    __attribute__((section("__DATA,__interpose"))) = { \
      (const void *)(uintptr_t)&replacement,        \
      (const void *)(uintptr_t)&replacee,           \
    }

UNO_TEST_INTERPOSE(uno_test_dlsym, dlsym);
UNO_TEST_INTERPOSE(uno_test_dlerror, dlerror);
#else
void *dlsym(void *library, const char *name) {
  return uno_test_dlsym(library, name);
}

char *dlerror(void) {
  return uno_test_dlerror();
}
#endif
