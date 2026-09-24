#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>

static int uno_test_loader_error = 0;

static void *uno_test_dlopen(const char *path, int mode) {
  (void)path;
  (void)mode;
  uno_test_loader_error = 1;
  return NULL;
}

static char *uno_test_dlerror(void) {
  if (uno_test_loader_error) {
    uno_test_loader_error = 0;
    return "forced missing crypto provider";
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
UNO_TEST_INTERPOSE(uno_test_dlopen, dlopen);
UNO_TEST_INTERPOSE(uno_test_dlerror, dlerror);
#else
void *dlopen(const char *path, int mode) {
  return uno_test_dlopen(path, mode);
}

char *dlerror(void) {
  return uno_test_dlerror();
}
#endif
