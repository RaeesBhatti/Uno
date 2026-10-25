// Linux/glibc host-boundary fault injection. The production Uno provider and
// generated adapters remain intact; only libdl/OpenSSL/malloc host results
// are changed. Successful derivation is always checked against real OpenSSL.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__aarch64__)
#define UNO_TEST_GLIBC_VERSION "GLIBC_2.17"
#elif defined(__x86_64__)
#define UNO_TEST_GLIBC_VERSION "GLIBC_2.2.5"
#else
#error "PBKDF2 host injection requires a supported Linux/glibc target"
#endif

extern void *__libc_malloc(size_t);
extern void __libc_free(void *);

static unsigned opened, closed, allocated, freed, erased, allocation_failures;
static int missing_symbol, expect_output;
static unsigned char *output;
static const size_t output_capacity = 1025;

static int mode_is(const char *name) {
  const char *mode = getenv("UNO_PBKDF2_HOST_FAILURE");
  return mode && strcmp(mode, name) == 0;
}

void *dlopen(const char *path, int flags) {
  void *(*real_open)(const char *, int) = dlvsym(RTLD_NEXT, "dlopen", UNO_TEST_GLIBC_VERSION);
  if (!real_open) abort();
  void *library = real_open(path, flags);
  if (library) opened++;
  return library;
}

int dlclose(void *library) {
  int (*real_close)(void *) = dlvsym(RTLD_NEXT, "dlclose", UNO_TEST_GLIBC_VERSION);
  if (!real_close) abort();
  int status = real_close(library);
  if (status == 0) closed++;
  return status;
}

char *dlerror(void) {
  if (missing_symbol) {
    missing_symbol = 0;
    return "injected unavailable OpenSSL symbol";
  }
  char *(*real_error)(void) = dlvsym(RTLD_NEXT, "dlerror", UNO_TEST_GLIBC_VERSION);
  if (!real_error) abort();
  return real_error();
}

static const struct evp_md_st *no_digest(void) { return NULL; }

static int failed_derivation(const char *password, int password_length,
                            const unsigned char *salt, int salt_length,
                            int iterations, const struct evp_md_st *digest,
                            int key_length, unsigned char *destination) {
  if (!password || password_length != 40 || !salt || salt_length != 0 ||
      iterations != 1 || !digest || key_length != 1024 || destination != output) abort();
  // Real host errors may initialize a prefix. Uno must not expose it and
  // must erase the complete allocation before freeing it.
  memset(destination, 0xa5, 1024);
  return 0;
}

void *dlsym(void *library, const char *name) {
  if ((strcmp(name, "PKCS5_PBKDF2_HMAC") == 0 && mode_is("missing-pbkdf2")) ||
      (strcmp(name, "EVP_sha256") == 0 && mode_is("missing-sha256"))) {
    missing_symbol = 1;
    return NULL;
  }
  void *(*real_symbol)(void *, const char *) = dlvsym(RTLD_NEXT, "dlsym", UNO_TEST_GLIBC_VERSION);
  if (!real_symbol) abort();
  void *symbol = real_symbol(library, name);
  if (!symbol) return NULL;
  if (strcmp(name, "EVP_sha256") == 0) {
    expect_output = 1;
    if (mode_is("null-digest")) return (void *)&no_digest;
  }
  if (strcmp(name, "PKCS5_PBKDF2_HMAC") == 0 && mode_is("derive-failure")) {
    return (void *)&failed_derivation;
  }
  return symbol;
}

void *malloc(size_t capacity) {
  if (expect_output && capacity == output_capacity) {
    expect_output = 0;
    if (mode_is("allocation-failure")) {
      allocation_failures++;
      return NULL;
    }
    if (output) abort();
    output = __libc_malloc(capacity);
    if (output) allocated++;
    return output;
  }
  return __libc_malloc(capacity);
}

void free(void *storage) {
  if (output && storage == output) {
    if (mode_is("derive-failure")) {
      for (size_t index = 0; index < output_capacity; index++) {
        if (output[index] != 0) abort();
      }
      erased++;
    }
    freed++;
    output = NULL;
  }
  __libc_free(storage);
}

__attribute__((destructor)) static void report_resources(void) {
  fprintf(stderr,
          "host-resources opened=%u closed=%u allocated=%u freed=%u erased=%u allocation_failures=%u\n",
          opened, closed, allocated, freed, erased, allocation_failures);
  if (output || opened != closed || allocated != freed) abort();
}
