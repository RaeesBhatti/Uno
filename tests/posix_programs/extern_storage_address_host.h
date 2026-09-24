#ifndef UNO_TEST_EXTERN_STORAGE_ADDRESS_HOST_H
#define UNO_TEST_EXTERN_STORAGE_ADDRESS_HOST_H

struct uno_test_task {
  int value;
};

static inline __attribute__((unused)) int uno_test_task_read(void *address) {
  return ((struct uno_test_task *)address)->value;
}

#endif
