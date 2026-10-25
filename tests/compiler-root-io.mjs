// Root reads are typed I/O failures, distinct from diagnostics in a loaded
// source graph. Exercise the production CLI without rewriting its library.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, mkdir, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/compiler-root-io.mjs <uno> <library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-root-io-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function run(args) {
  const result = spawnSync(compiler, args, { cwd: repository, env: environment, encoding: "utf8", timeout: 30_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null);
  return result;
}

try {
  const invalidUtf8 = join(scratch, "invalid-utf8.uno");
  const invalidSyntax = join(scratch, "invalid-syntax.uno");
  await writeFile(invalidUtf8, Buffer.from([0xff]));
  await writeFile(invalidSyntax, "export function main(): Int { return }\n");
  for (const [name, source, status] of [
    ["missing", join(scratch, "absent.uno"), 2],
    ["utf8", invalidUtf8, 2],
    ["syntax", invalidSyntax, 1],
  ]) {
    for (const command of ["check", "build"]) {
      const output = join(scratch, `${name}-${command}-output`);
      await mkdir(output);
      await writeFile(join(output, "sentinel"), "keep");
      const args = command === "build" ? [command, source, "--target", "web", "--out", output] : [command, source];
      const result = run(args);
      assert.equal(result.status, status, `${command} ${name}: expected exit ${status}\n${result.stdout}\n${result.stderr}`);
      assert.ok(result.stderr.length > 0, "failure must have an actionable diagnostic");
      assert.deepEqual(await readdir(output), ["sentinel"], "rejected input must not produce build artifacts");
    }
  }
  console.log("PASS production CLI: missing/invalid-UTF8 roots exit 2; loaded syntax errors exit 1; no artifacts");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
