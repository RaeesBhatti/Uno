// Verify the exact production LLVM List runtime with LLVM and a real C caller.
// Usage: node tests/native-list-efficiency.mjs <llvm-bin-directory>
// The Uno source fixture separately exercises compiler lowering when it is available.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { buildRuntimeProbe } from "./llvm-runtime.mjs";

assert.equal(process.argv.length, 3, "usage: node tests/native-list-efficiency.mjs <llvm-bin-directory>");
const llvm = resolve(process.argv[2]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-list-efficiency-"));

function run({ program, arguments: args }) {
  const result = spawnSync(program, args, { encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `${program} failed:\n${result.stdout}\n${result.stderr}`);
  return result.stdout;
}

try {
  const executable = await buildRuntimeProbe({
    llvmDirectory: llvm,
    emitterPath: join(repository, "src/emit_llvm.uno"),
    outputDirectory: scratch,
    entrypoints: ["uno_arc_list_empty", "uno_arc_list_array", "uno_arc_list_append", "uno_arc_list_prepend", "uno_arc_list_project", "uno_arc_list_drop", "uno_arc_list_length", "uno_arc_list_materialize", "uno_arc_v_some", "uno_arc_wrapper_project", "uno_arc_retain", "uno_arc_release", "uno_v_str", "uno_bytes_constant_time_equal"],
    extraIr: `\ndefine i64 @test_managed_bytes() {\nentry:\n  %bytes = load atomic i64, ptr @uno_managed_bytes monotonic, align 8\n  ret i64 %bytes\n}\n`
      + `define i64 @test_live_objects() {\nentry:\n  %objects = load atomic i64, ptr @uno_arc_live_objects monotonic, align 8\n  ret i64 %objects\n}\n`,
    driverSource: String.raw`
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
typedef struct { int64_t tag, payload; } UnoVal;
extern UnoVal uno_arc_list_empty(void);
extern UnoVal uno_arc_list_array(UnoVal *, int64_t);
extern UnoVal uno_arc_list_append(UnoVal, UnoVal);
extern UnoVal uno_arc_list_prepend(UnoVal, UnoVal);
extern UnoVal uno_arc_list_project(UnoVal, int64_t);
extern UnoVal uno_arc_list_drop(UnoVal, int64_t);
extern int64_t uno_arc_list_length(UnoVal);
extern void *uno_arc_list_materialize(UnoVal);
extern UnoVal uno_arc_v_some(UnoVal);
extern UnoVal uno_arc_wrapper_project(UnoVal);
extern UnoVal uno_v_str(const unsigned char *, int64_t);
extern UnoVal uno_bytes_constant_time_equal(UnoVal, UnoVal);
extern void uno_arc_retain(UnoVal);
extern void uno_arc_release(UnoVal);
extern int64_t test_managed_bytes(void);
extern int64_t test_live_objects(void);
static UnoVal integer(int64_t value) { return (UnoVal){1, value}; }
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static void expect(UnoVal list, const int64_t *values, int64_t length) {
  assert(uno_arc_list_length(list) == length);
  for (int64_t index = 0; index < length; index++) {
    UnoVal item = uno_arc_list_project(list, index);
    assert(item.tag == 1 && item.payload == values[index]);
    uno_arc_release(item);
  }
}
static void semantics(void) {
  // Exercise native Bytes comparison through its actual managed storage ABI.
  const unsigned char bytes[] = {0, 17, 128, 255, 42};
  UnoVal left = uno_v_str(bytes, sizeof(bytes));
  UnoVal right = uno_v_str(bytes, sizeof(bytes));
  UnoVal equal = uno_bytes_constant_time_equal(left, right);
  assert(equal.tag == 2 && equal.payload == 1);
  UnoVal empty_bytes = uno_v_str(NULL, 0);
  UnoVal empty_equal = uno_bytes_constant_time_equal(empty_bytes, empty_bytes);
  assert(empty_equal.tag == 2 && empty_equal.payload == 1);
  UnoVal short_bytes = uno_v_str(bytes, sizeof(bytes) - 1);
  UnoVal different_length = uno_bytes_constant_time_equal(left, short_bytes);
  UnoVal reversed_length = uno_bytes_constant_time_equal(short_bytes, left);
  assert(different_length.tag == 2 && different_length.payload == 0);
  assert(reversed_length.tag == 2 && reversed_length.payload == 0);
  for (int index = 0; index < (int)sizeof(bytes); index++) {
    unsigned char changed[sizeof(bytes)]; memcpy(changed, bytes, sizeof(bytes));
    changed[index] ^= 1;
    UnoVal different = uno_v_str(changed, sizeof(changed));
    UnoVal result = uno_bytes_constant_time_equal(left, different);
    assert(result.tag == 2 && result.payload == 0);
    uno_arc_release(result); uno_arc_release(different);
  }
  uno_arc_release(left); uno_arc_release(right); uno_arc_release(equal);
  uno_arc_release(empty_bytes); uno_arc_release(empty_equal); uno_arc_release(short_bytes);
  uno_arc_release(different_length); uno_arc_release(reversed_length);
  UnoVal items[] = {integer(1), integer(2), integer(3)};
  UnoVal original = uno_arc_list_array(items, 3);
  UnoVal appended = uno_arc_list_append(integer(4), original);
  expect(appended, (int64_t[]){1,2,3,4}, 4);
  UnoVal extended = uno_arc_list_append(integer(5), appended);
  UnoVal prepended = uno_arc_list_prepend(integer(0), appended);
  UnoVal suffix = uno_arc_list_drop(appended, 2);
  UnoVal suffix_append = uno_arc_list_append(integer(6), suffix);
  UnoVal suffix_prepend = uno_arc_list_prepend(integer(2), suffix);
  expect(appended, (int64_t[]){1,2,3,4}, 4);
  uno_arc_release(appended);
  expect(original, (int64_t[]){1,2,3}, 3);
  expect(extended, (int64_t[]){1,2,3,4,5}, 5);
  expect(prepended, (int64_t[]){0,1,2,3,4}, 5);
  expect(suffix, (int64_t[]){3,4}, 2);
  expect(suffix_append, (int64_t[]){3,4,6}, 3);
  expect(suffix_prepend, (int64_t[]){2,3,4}, 3);
  UnoVal same = uno_arc_list_drop(suffix, 0);
  UnoVal negative = uno_arc_list_drop(suffix, -1);
  UnoVal empty = uno_arc_list_drop(suffix, 100);
  expect(same, (int64_t[]){3,4}, 2);
  expect(negative, (int64_t[]){3,4}, 2);
  assert(uno_arc_list_length(empty) == 0);
  uno_arc_release(same); uno_arc_release(negative); uno_arc_release(empty);
  uno_arc_release(original); uno_arc_release(extended); uno_arc_release(prepended);
  uno_arc_release(suffix); uno_arc_release(suffix_append); uno_arc_release(suffix_prepend);
  // Cached values are borrowed; replacing a cached base must acquire real child ownership.
  UnoVal child = uno_arc_v_some(integer(17));
  UnoVal managed = uno_arc_list_append(child, uno_arc_list_empty());
  uno_arc_release(child);
  uno_arc_list_materialize(managed);
  UnoVal managed_next = uno_arc_list_append(integer(18), managed);
  uno_arc_release(managed);
  UnoVal projected = uno_arc_list_project(managed_next, 0);
  uno_arc_release(managed_next);
  UnoVal unwrapped = uno_arc_wrapper_project(projected);
  assert(unwrapped.tag == 1 && unwrapped.payload == 17);
  uno_arc_release(unwrapped); uno_arc_release(projected);
  // Keep every old version alive while branching through mixed cached and uncached shapes.
  UnoVal versions[64]; int64_t values[64][64]; int64_t lengths[64] = {0};
  uint32_t shape = 17;
  versions[0] = uno_arc_list_empty();
  for (int i = 1; i < 64; i++) {
    shape = shape * 1664525u + 1013904223u;
    int base = shape % i;
    int64_t length = lengths[base];
    if (i % 3 == 0) {
      int64_t amount = i % (length + 2);
      int64_t skipped = amount < length ? amount : length;
      versions[i] = uno_arc_list_drop(versions[base], amount);
      lengths[i] = length - skipped;
      memcpy(values[i], values[base] + skipped, lengths[i] * sizeof(int64_t));
    } else if (i % 3 == 1) {
      versions[i] = uno_arc_list_append(integer(i), versions[base]);
      memcpy(values[i], values[base], length * sizeof(int64_t));
      values[i][length] = i; lengths[i] = length + 1;
    } else {
      versions[i] = uno_arc_list_prepend(integer(i), versions[base]);
      values[i][0] = i;
      memcpy(values[i] + 1, values[base], length * sizeof(int64_t));
      lengths[i] = length + 1;
    }
    if (i % 5 == 0) uno_arc_list_materialize(versions[i]);
    for (int prior = 0; prior <= i; prior++) expect(versions[prior], values[prior], lengths[prior]);
  }
  for (int i = 63; i >= 0; i--) uno_arc_release(versions[i]);
  assert(test_managed_bytes() == 0 && test_live_objects() == 0);
}
int main(int argc, char **argv) {
  assert(argc == 3);
  int n = atoi(argv[2]);
  if (!strcmp(argv[1], "negative-index")) { uno_arc_list_project(uno_arc_list_empty(), -1); return 0; }
  if (!strcmp(argv[1], "large-index")) { uno_arc_list_project(uno_arc_list_append(integer(1), uno_arc_list_empty()), 1); return 0; }
  if (!strcmp(argv[1], "negative-length")) { uno_arc_list_array(NULL, -1); return 0; }
  if (!strcmp(argv[1], "invalid-base")) { uno_arc_list_append(integer(1), integer(2)); return 0; }
  semantics();
  UnoVal list = uno_arc_list_empty();
  double start = now();
  int interleaved = !strcmp(argv[1], "interleaved-head");
  int prepend = !strcmp(argv[1], "prepend");
  int indexed = !strcmp(argv[1], "indexed");
  int64_t peak = 0;
  for (int i = 0; i < n; i++) {
    UnoVal next = prepend ? uno_arc_list_prepend(integer(i), list) : uno_arc_list_append(integer(i), list);
    uno_arc_release(list); list = next;
    if (interleaved) {
      UnoVal head = uno_arc_list_project(list, 0);
      assert(head.payload == 0); uno_arc_release(head);
      int64_t bytes = test_managed_bytes(); if (bytes > peak) peak = bytes;
      assert(bytes <= 96LL * (i + 1) + 4096);
    }
  }
  double built = now();
  int64_t sum = 0;
  for (int i = 0; i < n; i++) {
    UnoVal item = uno_arc_list_project(list, indexed ? i : 0);
    assert(item.tag == 1 && item.payload == (prepend ? n - i - 1 : i));
    sum += item.payload; uno_arc_release(item);
    if (!indexed) { UnoVal tail = uno_arc_list_drop(list, 1); uno_arc_release(list); list = tail; }
  }
  double end = now(); uno_arc_release(list);
  assert(sum == (int64_t)n * (n - 1) / 2);
  assert(test_managed_bytes() == 0 && test_live_objects() == 0);
  printf("{\"mode\":\"%s\",\"n\":%d,\"build_ms\":%.3f,\"traverse_ms\":%.3f,\"peak_bytes\":%lld}\n", argv[1], n, (built-start)*1000, (end-built)*1000, (long long)peak);
  return 0;
}
`,
  });
  for (const mode of ["negative-index", "large-index", "negative-length", "invalid-base"]) {
    const result = spawnSync(executable, [mode, "1"], { encoding: "utf8", timeout: 10_000 });
    assert.ifError(result.error);
    assert.notEqual(result.status, 0, `${mode} must be rejected`);
    assert.match(result.stdout + result.stderr, /ARC allocation failed or invalid/, `${mode} must report the invalid input`);
  }
  const measurements = [];
  for (const mode of ["append", "prepend", "indexed", "interleaved-head"]) {
    const sizes = mode === "interleaved-head" ? [4000, 8000] : [10000, 20000, 40000];
    for (const size of sizes) {
      const measurement = JSON.parse(run({ program: executable, arguments: [mode, String(size)] }));
      measurements.push(measurement);
      process.stdout.write(`${JSON.stringify(measurement)}\n`);
    }
  }
  const append = measurements.filter((measurement) => measurement.mode === "append");
  assert.ok(append[2].traverse_ms < Math.max(append[0].traverse_ms * 10, 50), "forward traversal must avoid quadratic growth");
  const interleaved = measurements.filter((measurement) => measurement.mode === "interleaved-head");
  assert.ok(interleaved[1].peak_bytes < interleaved[0].peak_bytes * 2.1, "historical traversal caches must not accumulate");
  process.stdout.write("native List semantics, ownership, invalid inputs, forward traversal, retained memory, and Bytes comparison ABI: ok\n");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
