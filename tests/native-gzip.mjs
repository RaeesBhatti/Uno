// Production Uno/zlib interoperability and real loader-isolation contracts.
// Run inside tools/safe-build. TMPDIR selects the scratch parent.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { gunzipSync, gzipSync } from "node:zlib";

assert.equal(process.argv.length, 5, "usage: node tests/native-gzip.mjs <uno> <llvm-bin-directory> <compiler-library>");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const compilerLibrary = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-gzip-"));
const dist = join(scratch, "dist");
const environment = {
  ...process.env,
  UNO_MAX_HEAP_BYTES: "402653184", UNO_STACK_SIZE: "67108864",
  UNO_OPT_BIN: join(llvm, "opt"), UNO_CLANG_BIN: join(llvm, "clang"),
  UNO_GZIP_TEST_ROOT: scratch, UNO_GZIP_TEST_MODE: "vectors",
};
delete environment.UNO_LIB;
delete environment.LD_PRELOAD;
delete environment.LD_LIBRARY_PATH;
delete environment.DYLD_INSERT_LIBRARIES;
delete environment.DYLD_LIBRARY_PATH;

function run({ program, arguments: args, env, timeout }) {
  const result = spawnSync(program, args, { cwd: repository, env, encoding: "utf8", timeout, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `${program} failed (status=${result.status}, signal=${result.signal}):\n${result.stdout}\n${result.stderr}`);
  return result;
}

let completed = false;
try {
  await mkdir(join(dist, "bin"), { recursive: true });
  await cp(compiler, join(dist, "bin/uno"));
  await cp(join(repository, "lib"), join(dist, "lib"), { recursive: true });
  await cp(join(compilerLibrary, ".uno-distribution-version"), join(dist, "lib/.uno-distribution-version"));
  const document = Buffer.from("<!doctype html><html><body><article><h1>Uno commerce</h1><p>A repeated product description &amp; price.</p></article></body></html>\n");
  const html = Buffer.alloc(1024 * 1024);
  for (let at = 0; at < html.length; at += document.length) document.copy(html, at);
  const inputs = { empty: Buffer.alloc(0), small: Buffer.from("Hello gzip!\nUnicode: café 🌍\nNUL:\0end"), html, random: randomBytes(1024 * 1024) };
  for (const [name, bytes] of Object.entries(inputs)) await writeFile(join(scratch, name), bytes);
  run({ program: join(dist, "bin/uno"), arguments: ["check", join(dist, "lib/std/posix/compress/gzip.uno")], env: environment, timeout: 60_000 });
  const forged = spawnSync(join(dist, "bin/uno"), ["check", "tests/fixtures/gzip_level_forge.uno"], { cwd: repository, env: environment, encoding: "utf8", timeout: 60_000 });
  assert.ifError(forged.error);
  assert.equal(forged.status, 1);
  assert.match(forged.stdout + forged.stderr, /E0634/);
  const out = join(scratch, "native");
  run({ program: join(dist, "bin/uno"), arguments: ["build", "tests/build_programs/gzip_native.uno", "--target", "posix", "--out", out], env: environment, timeout: 180_000 });
  const binary = join(out, "gzip_native");
  const result = run({ program: binary, arguments: [], env: environment, timeout: 30_000 });
  assert.equal(result.stderr.trim().split("\n").length, 3);
  assert.match(result.stderr, /gzip.level: value must be between 1 and 9/);
  assert.match(result.stderr, /gzip.compress: input must fit within 64 MiB/);
  for (const [name, input] of Object.entries(inputs)) {
    for (const level of [1, 6, 9]) {
      const compressed = await readFile(join(scratch, `${name}.${level}.gz`));
      assert.equal(compressed[0], 0x1f); assert.equal(compressed[1], 0x8b); assert.equal(compressed[2], 8);
      assert.deepEqual(gunzipSync(compressed), input, `${name} at level ${level}`);
    }
  }
  console.log("native gzip: 12 RFC 1952 members match Node gunzip byte-for-byte (empty, text, 1 MiB HTML, 1 MiB random; levels 1/6/9)");
  console.log("native gzip: levels 0/10 rejected; 64 MiB + 1 input rejected; 0 and 64 MiB accepted");
  const ours = (await readFile(join(scratch, "html.6.gz"))).length;
  const node = gzipSync(html, { level: 6 }).length;
  const match = /^gzip benchmark 100 MiB elapsed_ms=(\d+)\s*$/.exec(result.stdout);
  assert.ok(match, result.stdout);
  const milliseconds = Number(match[1]);
  assert.ok(milliseconds > 0);
  console.log(`native gzip: HTML level 6 ours=${ours} bytes Node=${node} bytes; ${(100 * 1024 * 1024 / 1e6 / (milliseconds / 1000)).toFixed(2)} MB/s (${milliseconds} ms, 100 calls including loading, input copy and cleanup)`);

  const repeated = run({ program: binary, arguments: [], env: { ...environment, UNO_GZIP_TEST_MODE: "repeat", UNO_MAX_HEAP_BYTES: "2097152" }, timeout: 30_000 });
  assert.equal(repeated.stdout + repeated.stderr, "");
  console.log("native gzip: constructor forgery rejected at check time; 1024 successful calls fit a 2 MiB managed heap");

  // A new mount namespace contains only this executable and its actual startup
  // dependencies. zlib is absent; no dlopen/dlsym or zlib implementation mocks.
  assert.equal(process.platform, "linux", "real missing-library isolation currently requires Linux/bubblewrap");
  const dependencies = run({ program: "ldd", arguments: [binary], env: environment, timeout: 10_000 }).stdout;
  assert.doesNotMatch(dependencies, /libz\./, "gzip must have no link-time zlib dependency");
  const paths = [...new Set([...dependencies.matchAll(/(?:=>\s+)?(\/[^\s()]+)/g)].map((item) => item[1]))];
  assert.ok(paths.length > 0);
  const isolate = ["--unshare-all", "--die-with-parent", "--tmpfs", "/", "--ro-bind", binary, "/gzip"];
  const directories = new Set();
  for (const path of paths) {
    const directory = dirname(path);
    if (!directories.has(directory)) { isolate.push("--dir", directory); directories.add(directory); }
    isolate.push("--ro-bind", path, path);
  }
  isolate.push("--", "/gzip");
  const missing = run({ program: "bwrap", arguments: isolate, env: { ...environment, UNO_GZIP_TEST_MODE: "missing" }, timeout: 15_000 });
  assert.equal(missing.stdout, "");
  assert.match(missing.stderr, /gzip.compress: system zlib is unavailable/);
  assert.equal(missing.stderr.trim().split("\n").length, 1);
  console.log("native gzip: real missing zlib in isolated filesystem returns and logs GzipError; no link-time dependency");
  completed = true;
} finally {
  if (completed) await rm(scratch, { recursive: true, force: true });
  else console.error(`native gzip: failure artifacts retained at ${scratch}`);
}
