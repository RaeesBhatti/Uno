// Exercise the actual emitted nullary closure and library-root snapshot ABI.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { buildRuntimeProbe } from "./llvm-runtime.mjs";

assert.equal(process.argv.length, 3, "usage: node tests/native-invocation.mjs <llvm-bin-directory>");
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const emitterPath = join(repository, "src/emit_llvm.uno");
const emitter = await readFile(emitterPath, "utf8");
const start = emitter.indexOf('    + "#include <pthread.h>\\n"');
const end = emitter.indexOf("    + emitModuleCheckRuntime", start);
assert.ok(start >= 0 && end > start, "emitted library root adapter missing");
const adapter = [...emitter.slice(start, end).matchAll(/^\s*\+\s*("(?:[^"\\]|\\.)*")/gm)]
  .map((match) => JSON.parse(match[1])).join("");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-invocation-"));

try {
  const executable = await buildRuntimeProbe({
    llvmDirectory: resolve(process.argv[2]), emitterPath, outputDirectory: scratch,
    entrypoints: ["uno_apply0", "uno_v_fn_env", "uno_v_str", "uno_as_cstr", "uno_arc_list_array", "uno_arc_list_project", "uno_arc_retain", "uno_arc_release"],
    extraIr: "", driverSource: String.raw`
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <string.h>
#include <assert.h>
#include <stdio.h>
typedef struct { int64_t tag, payload; } UnoVal;
extern UnoVal uno_apply0(UnoVal);
extern UnoVal uno_v_fn_env(void *, int64_t, UnoVal);
extern UnoVal uno_v_str(const char *, int64_t);
extern const char *uno_as_cstr(UnoVal);
extern UnoVal uno_arc_list_array(UnoVal *, int64_t);
extern UnoVal uno_arc_list_project(UnoVal, int64_t);
extern void uno_arc_release(UnoVal);
` + adapter + String.raw`
static _Atomic int initializations = 0;
static UnoVal initializer;
static UnoVal captured(UnoVal environment) { return uno_arc_list_project(environment, 0); }
static UnoVal initialize(UnoVal environment) {
  (void)environment;
  atomic_fetch_add(&initializations, 1);
  const char *root = getenv("UNO_INVOCATION_TEST_ROOT"); assert(root);
  return uno_v_str(root, strlen(root));
}
static void *lookup(void *unused) {
  (void)unused;
  UnoVal value = uno_compiler_library_root_snapshot(initializer);
  assert(strcmp(uno_as_cstr(value), "/original") == 0);
  uno_arc_release(value);
  return NULL;
}
int main(int argc, char **argv) {
  UnoVal text = uno_v_str("captured", 8);
  UnoVal environment = uno_arc_list_array(&text, 1);
  UnoVal closure = uno_v_fn_env(captured, 0, environment);
  uno_arc_release(text);
  uno_arc_release(environment);
  if (argc > 1 && strcmp(argv[1], "invalid-arity") == 0) {
    UnoVal invalid = uno_v_fn_env(captured, 1, (UnoVal){0, 0});
    (void)uno_apply0(invalid);
    return 99;
  }
  UnoVal result = uno_apply0(closure);
  uno_arc_release(closure);
  assert(strcmp(uno_as_cstr(result), "captured") == 0);
  uno_arc_release(result);
  assert(setenv("UNO_INVOCATION_TEST_ROOT", "/original", 1) == 0);
  initializer = uno_v_fn_env(initialize, 0, (UnoVal){0, 0});
  pthread_t workers[32];
  for (int i = 0; i < 32; i++) assert(pthread_create(&workers[i], NULL, lookup, NULL) == 0);
  for (int i = 0; i < 32; i++) assert(pthread_join(workers[i], NULL) == 0);
  assert(atomic_load(&initializations) == 1);
  assert(setenv("UNO_INVOCATION_TEST_ROOT", "/changed", 1) == 0);
  lookup(NULL);
  assert(atomic_load(&initializations) == 1);
  uno_arc_release(initializer);
  puts("native nullary callbacks and immutable concurrent library snapshot: ok");
  return 0;
}
`,
  });
  const valid = spawnSync(executable, [], { encoding: "utf8", timeout: 10_000 });
  assert.ifError(valid.error);
  assert.equal(valid.status, 0, valid.stderr);
  process.stdout.write(valid.stdout);
  const invalid = spawnSync(executable, ["invalid-arity"], { encoding: "utf8", timeout: 10_000 });
  assert.ifError(invalid.error);
  assert.ok(invalid.status !== 0);
  assert.match(invalid.stderr, /uno panic:/);
} finally {
  await rm(scratch, { recursive: true, force: true });
}
