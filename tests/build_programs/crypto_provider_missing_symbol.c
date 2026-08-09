#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>

static int ono_test_symbol_error = 0;

static void *ono_test_dlsym(void *library, const char *name) {
  (void)library;
  (void)name;
  ono_test_symbol_error = 1;
  return NULL;
}

static char *ono_test_dlerror(void) {
  if (ono_test_symbol_error) {
    ono_test_symbol_error = 0;
    return "forced missing crypto symbol";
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

ONO_TEST_INTERPOSE(ono_test_dlsym, dlsym);
ONO_TEST_INTERPOSE(ono_test_dlerror, dlerror);
#else
void *dlsym(void *library, const char *name) {
  return ono_test_dlsym(library, name);
}

char *dlerror(void) {
  return ono_test_dlerror();
}
#endif
