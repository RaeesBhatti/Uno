// Selected public contracts from check_basic/check_m5/codegen_basic/fmt_basic.
// DECISIONS.md R-FLOW-REFINE, R-OR-PATTERN, R-M3-10 and M6 scope cuts
// remain authoritative; current named calls and explicit exports are used.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFile, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/legacy-public-contracts.mjs <compiler> <library-root> <check|warnings|artifacts>");
assert.ok(process.argv[2] && process.argv[3], "compiler and library-root must not be empty");
const compiler = resolve(process.argv[2]);
const group = process.argv[4];
assert.ok(["check", "warnings", "artifacts"].includes(group), `unknown public contract group: ${group}`);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const fixtures = join(repository, "tests/fixtures/legacy-public-contracts");
const scratch = await mkdtemp(join(tmpdir(), "uno-legacy-public-"));
const environment = {
  ...process.env, UNO_LIB: resolve(process.argv[3]),
  UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184",
};
const failures = [];
let passed = 0;

function invoke({ command, args, status, timeoutMilliseconds }) {
  const result = spawnSync(command, args, {
    cwd: repository, env: environment, encoding: "utf8", timeout: timeoutMilliseconds,
    killSignal: "SIGKILL", maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  const context = `${command} ${args.join(" ")}\n${result.stdout}\n${result.stderr}`;
  assert.equal(result.signal, null, `terminated by ${result.signal}: ${context}`);
  assert.equal(result.status, status, context);
  return result;
}

async function verify({ name, run }) {
  try {
    await run();
    passed += 1;
    process.stdout.write(`PASS ${group}/${name}\n`);
  } catch (error) {
    failures.push(name);
    process.stderr.write(`FAIL ${group}/${name}: ${error.stack}\n`);
  }
}

async function build({ source, target }) {
  const name = basename(source, ".uno");
  const output = join(scratch, `${name}-${target}`);
  invoke({ command: compiler, args: ["build", source, "--target", target, "--out", output], status: 0, timeoutMilliseconds: 120_000 });
  const artifact = join(output, target === "web" ? `${name}.mjs` : name);
  assert.ok((await readFile(artifact)).length > 0, `${name}: compiler must emit ${target} artifact`);
  return { output, artifact };
}

async function execute({ artifact, target, status }) {
  invoke({
    command: target === "web" ? process.execPath : artifact,
    args: target === "web" ? [join(repository, "tests/web-esm-runner.mjs"), artifact] : [],
    status, timeoutMilliseconds: 30_000,
  });
}

try {
  if (group === "check") {
    const cases = [
      { name: "flow-option", diagnostic: null },
      { name: "flow-nonzero", diagnostic: null },
      { name: "flow-custom-presence", diagnostic: null },
      { name: "flow-or-consistent", diagnostic: null },
      { name: "flow-match-payload", diagnostic: null },
      { name: "flow-field", diagnostic: null },
      { name: "flow-unguarded-option", diagnostic: "E0841" },
      { name: "flow-merged-option", diagnostic: "E0841" },
      { name: "flow-zero-divisor", diagnostic: "E0413" },
      { name: "flow-dead-fallthrough", diagnostic: "E0805" },
      { name: "flow-custom-three", diagnostic: "E0841" },
      { name: "flow-or-missing", diagnostic: "E0401" },
      { name: "flow-or-renamed", diagnostic: "E0401" },
      { name: "flow-unguarded-field", diagnostic: "E0841" },
      { name: "flow-dead-field", diagnostic: "E0805" },
    ];
    for (const { name, diagnostic } of cases) {
      await verify({ name: `${name}/check`, run: async () => {
        const result = invoke({ command: compiler, args: ["check", join(fixtures, `${name}.uno`)], status: diagnostic === null ? 0 : 1, timeoutMilliseconds: 30_000 });
        if (diagnostic === null) assert.doesNotMatch(result.stderr, /error\[E\d{4}\]/);
        else {
          assert.ok(result.stderr.includes(`error[${diagnostic}]`), `${name}: rejection must identify ${diagnostic}\n${result.stderr}`);
          if (name.startsWith("flow-or-")) assert.match(result.stderr, /or-pattern|binding/i, "or-pattern rejection must identify its inconsistent bindings");
        }
      } });
      for (const target of ["posix", "web"]) {
        await verify({ name: `${name}/${target}`, run: async () => {
          if (diagnostic === null) {
            const { artifact } = await build({ source: join(fixtures, `${name}.uno`), target });
            await execute({ artifact, target, status: 0 });
          } else {
            const output = join(scratch, `${name}-${target}`);
            await mkdir(output);
            await writeFile(join(output, "marker"), "keep existing output\n");
            const result = invoke({ command: compiler, args: ["build", join(fixtures, `${name}.uno`), "--target", target, "--out", output], status: 1, timeoutMilliseconds: 30_000 });
            assert.ok(result.stderr.includes(`error[${diagnostic}]`), `${name}: build must identify ${diagnostic}\n${result.stderr}`);
            if (name.startsWith("flow-or-")) assert.match(result.stderr, /or-pattern|binding/i);
            assert.deepEqual(await readdir(output), ["marker"], `${name}: rejection must not emit artifacts`);
            assert.equal(await readFile(join(output, "marker"), "utf8"), "keep existing output\n");
          }
        } });
      }
    }
  } else if (group === "warnings") {
    // The session-approved E0311 export-interface boundary supersedes the
    // old annotation warning. Its rejection cases live in the checker corpus.
    const cases = [
      { name: "warning-private", warning: null },
      { name: "warning-propagation", warning: /warning: .*should terminate its binding/ },
      { name: "warning-binding", warning: null },
    ];
    for (const { name, warning } of cases) {
      await verify({ name: `${name}/warning`, run: async () => {
        const path = join(scratch, `${name}-warning.uno`);
        await copyFile(join(fixtures, `${name}.uno`), path);
        const result = invoke({ command: compiler, args: ["fmt", path], status: 0, timeoutMilliseconds: 30_000 });
        assert.doesNotMatch(result.stdout, /warning:|error\[/, "warnings must be separate from successful stdout records");
        assert.doesNotMatch(result.stderr, /error\[E\d{4}\]/, "successful warnings must not become diagnostics");
        if (warning === null) assert.doesNotMatch(result.stderr, /warning:/, "binding-root propagation and private annotations do not warn");
        else assert.match(result.stderr, warning, "successful formatting must retain its warning stream");
        invoke({ command: compiler, args: ["fmt", "--check", path], status: 0, timeoutMilliseconds: 30_000 });
      } });
      if (name !== "warning-private") {
        for (const target of ["posix", "web"]) {
          await verify({ name: `${name}/${target}`, run: async () => {
            const path = join(scratch, `${name}.uno`);
            await copyFile(join(fixtures, `${name}.uno`), path);
            invoke({ command: compiler, args: ["fmt", path], status: 0, timeoutMilliseconds: 30_000 });
            invoke({ command: compiler, args: ["check", path], status: 0, timeoutMilliseconds: 30_000 });
            const { artifact } = await build({ source: path, target });
            await execute({ artifact, target, status: 0 });
          } });
        }
      }
    }
  } else if (group === "artifacts") {
    for (const name of ["artifact-test-erasure", "artifact-record-freeze", "artifact-type-erasure"]) {
      for (const target of ["posix", "web"]) {
        await verify({ name: `${name}/${target}`, run: async () => {
          const { output, artifact } = await build({ source: join(fixtures, `${name}.uno`), target });
          const emitted = await readFile(join(output, `${name}.${target === "web" ? "mjs" : "ll"}`), "utf8");
          if (name === "artifact-test-erasure") {
            assert.doesNotMatch(emitted, /ERASED_TEST_(?:MARKER|PANIC)_42/, "test declarations must be typechecked, stripped, and never execute");
          }
          if (target === "web" && name === "artifact-type-erasure") {
            assert.doesNotMatch(emitted, /import\s*\{[^}]*\bOutOfRange\b/, "a type-only import must not require an ESM value binding");
          }
          if (target === "web" && name === "artifact-record-freeze") {
            const module = await import(pathToFileURL(artifact).href);
            const packet = module.packet();
            assert.equal(packet.count, 2);
            assert.equal(packet.inner.value, 1);
            assert.ok(Object.isFrozen(packet), "compiled named product must produce an immutable record");
            assert.ok(Object.isFrozen(packet.inner), "compiled nested record must be immutable too");
            assert.equal(Reflect.set(packet, "count", 99), false);
            assert.equal(Reflect.set(packet.inner, "value", 99), false);
            assert.equal(packet.count, 2);
            assert.equal(packet.inner.value, 1);
          }
          await execute({ artifact, target, status: name === "artifact-type-erasure" ? 7 : 0 });
        } });
      }
    }
  }
  process.stdout.write(`legacy public contracts/${group}: ${passed} passed; ${failures.length} failed\n`);
  assert.equal(failures.length, 0, `public ${group} contracts failed: ${failures.join(", ")}`);
} finally {
  await rm(scratch, { recursive: true, force: true });
}
