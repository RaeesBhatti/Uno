#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>

static int ono_test_loader_error = 0;

static void *ono_test_dlopen(const char *path, int mode) {
  (void)path;
  (void)mode;
  ono_test_loader_error = 1;
  return NULL;
}

static char *ono_test_dlerror(void) {
  if (ono_test_loader_error) {
    ono_test_loader_error = 0;
    return "forced missing crypto provider";
  }
  return NULL;
}

#if defined(__APPLE__)
#define ONO_TEST_INTERPOSE(replacement, replacee) \
  __attribute__((used)) static const struct {      \
    const void *replacement_address;               \
    const void *replaced_address;                   \
  } ono_test_interpose_##replacee                   \
    __attribute__((section("__DATA,__interpose"))) = { \
      (const void *)(uintptr_t)&replacement,        \
      (const void *)(uintptr_t)&replacee,           \
    }
ONO_TEST_INTERPOSE(ono_test_dlopen, dlopen);
ONO_TEST_INTERPOSE(ono_test_dlerror, dlerror);
#else
void *dlopen(const char *path, int mode) {
  return ono_test_dlopen(path, mode);
}

char *dlerror(void) {
  return ono_test_dlerror();
}
#endif
