#ifndef ONO_TEST_EXTERN_STORAGE_ADDRESS_HOST_H
#define ONO_TEST_EXTERN_STORAGE_ADDRESS_HOST_H

struct ono_test_task {
  int value;
};

static inline __attribute__((unused)) int ono_test_task_read(void *address) {
  return ((struct ono_test_task *)address)->value;
}

#endif
