// `uno run` build-directory ownership, content-addressed link cache and the
// explicit native profile, exercised through the real CLI. clang is wrapped
// only to observe which invocations link; the wrapper execs the real clang.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, cp, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/native-run-cache.mjs <uno> <llvm-bin> <compiler-library>");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const compilerLibrary = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-run-cache-"));
const cache = join(scratch, "cache");
const library = join(scratch, "lib");
const clangLog = join(scratch, "clang.log");
const clangWrapper = join(scratch, "clang");
const failures = [];

async function writeWrapper({ revision }) {
  // Count only executable links: partitioned builds also compile `.o` units.
  await writeFile(clangWrapper, `#!/bin/sh\n# revision ${revision}\nprevious=\nfor argument in "$@"; do if [ "$previous" = "-o" ]; then case "$argument" in *.o) ;; *) echo link >> "${clangLog}" ;; esac; fi; previous=$argument; done\nexec "${join(llvm, "clang")}" "$@"\n`);
  await chmod(clangWrapper, 0o755);
}

const environment = {
  ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184",
  UNO_OPT_BIN: join(llvm, "opt"), UNO_CLANG_BIN: clangWrapper,
};

function uno({ args, status }) {
  const result = spawnSync(compiler, args, { cwd: scratch, env: environment, encoding: "utf8", timeout: 300_000, maxBuffer: 16 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.status, status, `${args.join(" ")}\nstdout=${result.stdout}\nstderr=${result.stderr}`);
  return result;
}

async function links() {
  try { return (await readFile(clangLog, "utf8")).split("\n").filter((line) => line === "link").length; } catch (error) {
    if (error.code === "ENOENT") return 0;
    throw error;
  }
}

async function entries() {
  return (await readdir(join(cache, "entries"))).filter((name) => name.endsWith(".bin")).sort();
}

async function workDirectories() {
  return readdir(join(cache, "work"));
}

async function check(name, run) {
  try {
    await run();
    console.log(`PASS ${name}`);
  } catch (error) {
    failures.push(name);
    console.error(`FAIL ${name}: ${error.stack}`);
  }
}

const run = (source, ...rest) => ["run", "--cache-dir", cache, ...rest, source];

try {
  await cp(join(repository, "lib"), library, { recursive: true });
  await cp(join(compilerLibrary, ".uno-distribution-version"), join(library, ".uno-distribution-version"));
  await writeWrapper({ revision: 1 });
  await writeFile(join(scratch, "hello.uno"), 'import "posix:io"\nexport function main(): Int {\n  io.print(message: "cached hello")\n  return 0\n}\n');
  await writeFile(join(scratch, "exit3.uno"), "export function main(): Int { return 3 }\n");
  await writeFile(join(scratch, "aborts.uno"), 'import "posix:process"\nexport function main(): Int { return process.abort(reason: "deliberate abort") }\n');
  await writeFile(join(scratch, "invalid.uno"), 'export function main(): Int { return "not an Int" }\n');
  await writeFile(join(scratch, "library.uno"), "export function helper(): Int { return 1 }\n");

  await check("first run links once and leaves no build directory", async () => {
    const result = uno({ args: run("hello.uno"), status: 0 });
    assert.equal(result.stdout, "cached hello\n");
    assert.equal(await links(), 1);
    assert.equal((await entries()).length, 1);
    assert.deepEqual(await workDirectories(), []);
  });
  await check("unchanged inputs hit the cache without running the clang link", async () => {
    const result = uno({ args: run("hello.uno"), status: 0 });
    assert.equal(result.stdout, "cached hello\n");
    assert.equal(await links(), 1);
    assert.equal((await entries()).length, 1);
  });
  await check("changing the source misses", async () => {
    await writeFile(join(scratch, "hello.uno"), 'import "posix:io"\nexport function main(): Int {\n  io.print(message: "changed hello")\n  return 0\n}\n');
    const result = uno({ args: run("hello.uno"), status: 0 });
    assert.equal(result.stdout, "changed hello\n");
    assert.equal(await links(), 2);
    assert.equal((await entries()).length, 2);
  });
  await check("changing the library misses", async () => {
    const io = join(library, "std/posix/io.uno");
    const text = await readFile(io, "utf8");
    // A distinct exported function changes the emitted IR without changing behavior.
    await writeFile(io, text + "\nexport function runCacheLibraryProbe(): Int { return 41 }\n");
    uno({ args: run("hello.uno"), status: 0 });
    assert.equal(await links(), 3);
  });
  await check("changing the clang executable identity misses", async () => {
    await writeWrapper({ revision: 2 });
    uno({ args: run("hello.uno"), status: 0 });
    assert.equal(await links(), 4);
    uno({ args: run("hello.uno"), status: 0 });
    assert.equal(await links(), 4, "the new identity is cached in turn");
  });
  await check("the fast profile is a distinct cache entry", async () => {
    const before = (await entries()).length;
    const result = uno({ args: run("hello.uno", "--native-profile", "fast"), status: 0 });
    assert.equal(result.stdout, "changed hello\n");
    assert.equal(await links(), 5);
    assert.equal((await entries()).length, before + 1);
  });
  await check("a corrupted entry is detected, reported and rebuilt, never executed", async () => {
    for (const name of await entries()) await writeFile(join(cache, "entries", name), "#!/bin/sh\necho corrupted\n");
    const result = uno({ args: run("hello.uno"), status: 0 });
    assert.equal(result.stdout, "changed hello\n");
    assert.match(result.stderr, /does not match its recorded SHA-256/);
    assert.equal(await links(), 6);
  });
  await check("program failure leaves no build directory", async () => {
    uno({ args: run("exit3.uno"), status: 3 });
    assert.deepEqual(await workDirectories(), []);
  });
  await check("program signal leaves no build directory", async () => {
    uno({ args: run("aborts.uno"), status: 134 });
    assert.deepEqual(await workDirectories(), []);
  });
  await check("build failure leaves no build directory and nothing cached", async () => {
    const before = await entries();
    const result = uno({ args: run("invalid.uno"), status: 1 });
    assert.match(result.stderr, /error\[E/);
    assert.deepEqual(await workDirectories(), []);
    assert.deepEqual(await entries(), before);
  });
  await check("a native entry without `main` is a diagnostic before any IR is emitted", async () => {
    const linksBefore = await links();
    for (const args of [["build", "library.uno", "--target", "posix", "--native-profile", "fast", "--out", "library-out"], run("library.uno")]) {
      const result = uno({ args, status: 1 });
      assert.match(result.stderr, /error: native entry `[^`]*library\.uno` declares no `main` function/);
      assert.doesNotMatch(result.stderr, /undefined value|verifier|\.ll\b/);
    }
    assert.equal(await links(), linksBefore);
    assert.deepEqual(await workDirectories(), []);
  });
  await check("stale build directories of interrupted runs are swept", async () => {
    const stale = join(cache, "work", "run.interrupted");
    await mkdir(stale);
    await writeFile(join(stale, "partial.ll"), "; interrupted\n");
    spawnSync("touch", ["-d", "3 hours ago", stale]);
    uno({ args: run("exit3.uno"), status: 3 });
    assert.deepEqual(await workDirectories(), []);
  });
  await check("unknown native profiles and web profiles are rejected before any work", async () => {
    const linksBefore = await links();
    assert.match(uno({ args: ["run", "--native-profile", "turbo", "hello.uno"], status: 2 }).stderr, /unknown native profile `turbo`/);
    assert.match(uno({ args: ["build", "--native-profile", "turbo", "hello.uno"], status: 2 }).stderr, /unknown native profile `turbo`/);
    assert.match(uno({ args: ["build", "--target", "web", "--native-profile", "fast", "hello.uno"], status: 2 }).stderr, /applies only to `--target posix`/);
    assert.match(uno({ args: ["run", "--cache-dir", "relative", "hello.uno"], status: 2 }).stderr, /must be an absolute path/);
    assert.equal(await links(), linksBefore);
  });
  await check("native build manifests record the profile that produced the binary", async () => {
    uno({ args: ["build", "hello.uno", "--target", "posix", "--out", "release-out"], status: 0 });
    uno({ args: ["build", "hello.uno", "--target", "posix", "--native-profile", "fast", "--out", "fast-out"], status: 0 });
    const release = JSON.parse(await readFile(join(scratch, "release-out", "uno-native.json"), "utf8"));
    const fast = JSON.parse(await readFile(join(scratch, "fast-out", "uno-native.json"), "utf8"));
    assert.deepEqual([release.profile, release.optimization], ["release", "-O2"]);
    assert.deepEqual([fast.profile, fast.optimization], ["fast", "-O0"]);
    assert.equal(release.binary, "hello");
    const ran = spawnSync(join(scratch, "fast-out", "hello"), [], { encoding: "utf8" });
    assert.equal(ran.stdout, "changed hello\n");
  });
} finally {
  await rm(scratch, { recursive: true, force: true });
}
assert.deepEqual(failures, [], `native run cache contracts failed: ${failures.join(", ")}`);
