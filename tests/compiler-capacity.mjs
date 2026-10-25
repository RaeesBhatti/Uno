// Exercise the emitted compiler capacity adapter against real OS affinity.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { availableParallelism, platform, tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/compiler-capacity.mjs <compiler> <llvm-bin-directory> <library>");
const compiler = resolve(process.argv[2]), llvm = resolve(process.argv[3]);
const library = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-compiler-capacity-"));
const environment = { ...process.env, UNO_LIB: library, UNO_OPT_BIN: join(llvm, "opt"),
  UNO_CLANG_BIN: join(llvm, "clang"), UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function run({ command, args }) {
  const result = spawnSync(command, args, { cwd: repository, env: environment,
    encoding: "utf8", timeout: 180_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, result.stderr);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.equal(result.stderr, "");
  return result.stdout;
}

try {
  const output = join(scratch, "build");
  // Build output is useful diagnostic context, so only execution is required
  // to have an empty stderr; clang can emit target warnings during a build.
  const built = spawnSync(compiler, ["build", "tests/build_programs/compiler_capacity.uno",
    "--target", "posix", "--out", output], { cwd: repository, env: environment,
    encoding: "utf8", timeout: 180_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(built.error);
  assert.equal(built.signal, null, built.stderr);
  assert.equal(built.status, 0, built.stdout + built.stderr);
  const executable = join(output, "compiler_capacity");
  assert.equal(run({ command: executable, args: [] }), `${availableParallelism()}\n`);
  if (platform() === "linux") {
    const status = await readFile("/proc/self/status", "utf8");
    const match = status.match(/^Cpus_allowed_list:\s*([0-9,-]+)$/m);
    assert.ok(match, "kernel must expose the current CPU affinity");
    const cpus = [];
    for (const range of match[1].split(",")) {
      const [from, end] = range.split("-").map(Number);
      const to = end === undefined ? from : end;
      for (let cpu = from; cpu <= to; cpu++) cpus.push(cpu);
    }
    assert.ok(cpus.length > 0);
    for (const count of new Set([1, Math.min(2, cpus.length)])) {
      assert.equal(run({ command: "taskset", args: ["--cpu-list", cpus.slice(0, count).join(","), executable] }), `${count}\n`);
      console.log(`PASS emitted compiler capacity under ${count}-CPU affinity`);
    }
  }
  console.log("PASS emitted compiler capacity matches the OS execution budget");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
