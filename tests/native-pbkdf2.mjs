// Compile and run the production Uno/OpenSSL boundary, using Node's external
// OpenSSL implementation as the vector oracle. No crypto implementation mock.
// Usage: node tests/native-pbkdf2.mjs <uno> <llvm-bin-directory> <compiler-library>
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash, createHmac, pbkdf2Sync } from "node:crypto";
import { cp, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { performance } from "node:perf_hooks";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/native-pbkdf2.mjs <uno> <llvm-bin-directory> <compiler-library>");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const compilerLibrary = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-pbkdf2-"));
const library = join(scratch, "lib");
const environment = {
  ...process.env,
  UNO_LIB: library,
  UNO_MAX_HEAP_BYTES: "402653184",
  UNO_STACK_SIZE: "67108864",
  UNO_OPT_BIN: join(llvm, "opt"),
  UNO_CLANG_BIN: join(llvm, "clang"),
  CPATH: resolve(llvm, "../include"),
};
delete environment.UNO_PBKDF2_TEST_MODE;
delete environment.UNO_PBKDF2_HOST_FAILURE;
delete environment.LD_PRELOAD;
delete environment.DYLD_INSERT_LIBRARIES;

function run({ program, arguments: args, env, timeout }) {
  const result = spawnSync(program, args, { cwd: repository, env, encoding: "utf8", timeout, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `${program} failed:\n${result.stdout}\n${result.stderr}`);
  return result;
}

function build({ name }) {
  const output = join(scratch, name);
  run({ program: compiler, arguments: ["build", `tests/build_programs/${name}.uno`, "--target", "posix", "--out", output], env: environment, timeout: 180_000 });
  return join(output, name);
}

try {
  // Freeze the current production source library, with the selected compiler's
  // distribution marker. Never mutate or promote the installed distribution.
  await cp(join(repository, "lib"), library, { recursive: true });
  await cp(join(compilerLibrary, ".uno-distribution-version"), join(library, ".uno-distribution-version"));
  const vectors = build({ name: "crypto_pbkdf2_native" });
  const boundaries = build({ name: "crypto_pbkdf2_boundaries" });
  const started = performance.now();
  const derived = run({ program: vectors, arguments: [], env: environment, timeout: 15_000 });
  const elapsed = performance.now() - started;
  assert.equal(derived.stderr, "");
  const actual = Object.fromEntries(derived.stdout.trim().split("\n").map((line) => {
    const equals = line.indexOf("=");
    assert.ok(equals > 0);
    return [line.slice(0, equals), line.slice(equals + 1)];
  }));
  const cases = [
    { name: "one", password: "password", salt: "salt", iterations: 1, keyLength: 32 },
    { name: "two", password: "password", salt: "salt", iterations: 2, keyLength: 40 },
    { name: "4096", password: "password", salt: "salt", iterations: 4096, keyLength: 32 },
    { name: "unicode", password: "pässwörd🔑", salt: "sält🧂", iterations: 2, keyLength: 33 },
    { name: "nul", password: Buffer.from([112,97,115,115,0,119,111,114,100]), salt: Buffer.from([115,97,0,108,116]), iterations: 2, keyLength: 32 },
    { name: "empty", password: "", salt: "", iterations: 1, keyLength: 32 },
    { name: "empty-salt", password: "password", salt: "", iterations: 2, keyLength: 31 },
    { name: "empty-password", password: "", salt: "salt", iterations: 2, keyLength: 1 },
    { name: "long-password", password: "k".repeat(100), salt: "salt", iterations: 2, keyLength: 64 },
    { name: "maximum-key", password: "password", salt: "salt", iterations: 1, keyLength: 1024 },
    { name: "dashboard", password: "correct-horse-dashboard", salt: Buffer.alloc(32, 7), iterations: 100000, keyLength: 32 },
  ];
  const expected = Object.fromEntries(cases.map(({ name, password, salt, iterations, keyLength }) => [
    name, pbkdf2Sync(password, salt, iterations, keyLength, "sha256").toString("base64"),
  ]));
  assert.deepEqual(actual, expected);
  assert.equal(actual.dashboard, "mF6tRPUiSBugYyRnx86yUcpeplxZjj7YqC9kSBAZ8+E=");
  console.log(`native PBKDF2: ${cases.length} Node/OpenSSL vectors match; 100000-round workload plus vectors ${elapsed.toFixed(1)} ms (<15000 ms)`);

  const invalid = run({ program: boundaries, arguments: [], env: environment, timeout: 15_000 });
  assert.equal(invalid.stdout, "");
  assert.equal(invalid.stderr.trim().split("\n").length, 8);
  assert.match(invalid.stderr, /iterations must be between 1 and 1000000/);
  assert.match(invalid.stderr, /keyLength must be between 1 and 1024/);
  assert.match(invalid.stderr, /password and salt must each fit within 64 MiB/);
  const repeated = run({ program: boundaries, arguments: [], env: { ...environment, UNO_MAX_HEAP_BYTES: "2097152", UNO_PBKDF2_TEST_MODE: "repeat" }, timeout: 15_000 });
  assert.equal(repeated.stdout + repeated.stderr, "");
  console.log("native PBKDF2: eight rejected bounds, 1024 real successful calls in a 2 MiB managed heap");

  const extension = process.platform === "darwin" ? ".dylib" : ".so";
  const loaderInjection = join(scratch, `missing-library${extension}`);
  const flags = process.platform === "darwin" ? ["-dynamiclib"] : ["-fPIC", "-shared"];
  run({ program: join(llvm, "clang"), arguments: ["-std=c11", "-Wall", "-Wextra", "-Werror", ...flags, "tests/build_programs/crypto_provider_missing_library.c", "-o", loaderInjection], env: environment, timeout: 30_000 });
  const preload = process.platform === "darwin" ? "DYLD_INSERT_LIBRARIES" : "LD_PRELOAD";
  const unavailable = run({ program: boundaries, arguments: [], env: { ...environment, UNO_MAX_HEAP_BYTES: "2097152", UNO_PBKDF2_TEST_MODE: "failure", [preload]: loaderInjection }, timeout: 30_000 });
  assert.match(unavailable.stderr, /crypto\.pbkdf2Sha256: OpenSSL libcrypto 3 is unavailable/);
  assert.equal(unavailable.stdout, "");
  assert.doesNotMatch(unavailable.stderr, /private-test-password/);
  assert.equal(unavailable.stderr.trim().split("\n").length, 1024);
  console.log("native PBKDF2: missing host library returns and logs CryptoError on 1024 calls");

  if (process.platform === "linux") {
    assert.ok(process.report.getReport().header.glibcVersionRuntime, "detailed native PBKDF2 host fault injection requires Linux/glibc");
    const hostInjection = join(scratch, "host-failures.so");
    run({ program: join(llvm, "clang"), arguments: ["-std=c11", "-Wall", "-Wextra", "-Werror", "-fPIC", "-shared", "tests/build_programs/crypto_pbkdf2_host_failures.c", "-o", hostInjection, "-ldl"], env: environment, timeout: 30_000 });
    const modes = [
      { mode: "missing-pbkdf2", message: /PKCS5_PBKDF2_HMAC: OpenSSL libcrypto 3 is missing/, allocations: 0, erased: 0, allocationFailures: 0 },
      { mode: "missing-sha256", message: /EVP_sha256: OpenSSL libcrypto 3 is missing/, allocations: 0, erased: 0, allocationFailures: 0 },
      { mode: "null-digest", message: /EVP_sha256 returned no SHA-256 digest/, allocations: 1024, erased: 0, allocationFailures: 0 },
      { mode: "derive-failure", message: /PKCS5_PBKDF2_HMAC failed; check the host OpenSSL provider configuration/, allocations: 1024, erased: 1024, allocationFailures: 0 },
      { mode: "allocation-failure", message: /crypto\.pbkdf2Sha256: out of memory/, allocations: 0, erased: 0, allocationFailures: 1024 },
    ];
    for (const { mode, message, allocations, erased, allocationFailures } of modes) {
      const failed = run({ program: boundaries, arguments: [], env: { ...environment, UNO_MAX_HEAP_BYTES: "2097152", UNO_PBKDF2_TEST_MODE: "failure", UNO_PBKDF2_HOST_FAILURE: mode, LD_PRELOAD: hostInjection }, timeout: 30_000 });
      assert.equal(failed.stdout, "");
      assert.match(failed.stderr, message);
      assert.doesNotMatch(failed.stderr, /private-test-password/);
      const lines = failed.stderr.trim().split("\n");
      assert.equal(lines.length, 1025);
      assert.equal(lines.at(-1), `host-resources opened=1024 closed=1024 allocated=${allocations} freed=${allocations} erased=${erased} allocation_failures=${allocationFailures}`);
      console.log(`native PBKDF2: ${mode}, 1024 explicit errors with all libraries/output storage released`);
    }
  }

  // SHA-1, SHA-256 and HMAC-SHA-256 use libcrypto when it is usable and the
  // portable kernels otherwise; both must match Node's OpenSSL exactly.
  const digests = build({ name: "crypto_digest_native" });
  const large = Buffer.from("0123456789abcdef".repeat(65536));
  const digestVectors = [
    { name: "empty", key: Buffer.alloc(0), data: Buffer.alloc(0) },
    { name: "abc", key: Buffer.from("key"), data: Buffer.from("abc") },
    { name: "nul", key: Buffer.from([0, 1, 0]), data: Buffer.from([0, 0, 255, 0]) },
    { name: "block-key", key: Buffer.from("k".repeat(64)), data: Buffer.from("message") },
    { name: "long-key", key: Buffer.from("k".repeat(65)), data: Buffer.from("message") },
    { name: "unicode", key: Buffer.from("clé"), data: Buffer.from("déjà vu 🔑") },
    { name: "large", key: Buffer.from("secret"), data: large },
  ];
  const expectedDigests = digestVectors.flatMap(({ name, key, data }) => [
    `${name}.sha1=${createHash("sha1").update(data).digest("base64")}`,
    `${name}.sha256=${createHash("sha256").update(data).digest("base64")}`,
    `${name}.hmac=${createHmac("sha256", key).update(data).digest("base64")}`,
  ]).join("\n") + "\n";
  const native = run({ program: digests, arguments: [], env: environment, timeout: 30_000 });
  assert.equal(native.stderr, "");
  assert.equal(native.stdout, expectedDigests);
  const portable = run({ program: digests, arguments: [], env: { ...environment, [preload]: loaderInjection }, timeout: 120_000 });
  assert.equal(portable.stderr, "");
  assert.equal(portable.stdout, expectedDigests);
  console.log(`native digests: ${digestVectors.length * 3} Node/OpenSSL vectors match with libcrypto and with the portable fallback`);
  if (process.platform === "linux") {
    const hostInjection = join(scratch, "host-failures.so");
    for (const mode of ["missing-sha256", "null-digest"]) {
      const degraded = run({ program: digests, arguments: [], env: { ...environment, UNO_PBKDF2_HOST_FAILURE: mode, LD_PRELOAD: hostInjection }, timeout: 120_000 });
      assert.equal(degraded.stdout, expectedDigests);
      const [opened, closed] = degraded.stderr.match(/host-resources opened=(\d+) closed=(\d+) /).slice(1);
      assert.ok(Number(opened) > 0);
      assert.equal(opened, closed);
      console.log(`native digests: ${mode} falls back to the portable kernels with every library released`);
    }
  }
} finally {
  await rm(scratch, { recursive: true, force: true });
}
