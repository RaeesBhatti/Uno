#ifndef UNO_GLOBAL_EVALUATION_COUNTER_H
#define UNO_GLOBAL_EVALUATION_COUNTER_H
#include <stdint.h>
#include <stdio.h>
#include <stdatomic.h>
static _Atomic int64_t uno_probe_count = 0;
static inline int64_t uno_probe_tick(int64_t label) {
  int64_t count = atomic_fetch_add_explicit(&uno_probe_count, 1, memory_order_relaxed) + 1;
  fprintf(stdout, "tick %lld %lld\n", (long long)label, (long long)count);
  return count;
}
static inline int64_t uno_probe_calls(int64_t unused) {
  (void)unused;
  return atomic_load_explicit(&uno_probe_count, memory_order_relaxed);
}
#endif

static inline int64_t unoProbeTickValue(int64_t label) { return uno_probe_tick(label); }
static inline int64_t unoProbeCallsValue(int64_t unused) { return uno_probe_calls(unused); }
