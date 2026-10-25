// Module values use the real native/web compiler and real pthread job runner.
// Usage: node tests/native-module-globals.mjs <uno> <llvm-bin-directory> <library>
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/native-module-globals.mjs <uno> <llvm-bin-directory> <library>");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const library = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-globals-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184", UNO_OPT_BIN: join(llvm, "opt"), UNO_CLANG_BIN: join(llvm, "clang"), CPATH: resolve(llvm, "../include") };
const failures = [];
const tick = "tick 10 1\ntick 20 2\ntick 30 3\n";
try {
  for (const name of ["identity", "effects", "imported_effects", "dependency_order", "closure", "imported_closure", "concurrency", "references"]) {
    for (const target of ["concurrency", "references"].includes(name) ? ["posix"] : ["posix", "web"]) {
      try {
        const output = join(scratch, name + "-" + target);
        const built = spawnSync(compiler, ["build", `tests/build_programs/module_globals/${name}.uno`, "--target", target, "--out", output], { cwd: repository, env: environment, encoding: "utf8", timeout: 180_000, maxBuffer: 4 * 1024 * 1024 });
        assert.ifError(built.error);
        assert.equal(built.status, 0, built.stderr);
        const program = target === "posix" ? join(output, name) : process.execPath;
        const args = target === "posix" ? [] : ["--input-type=module", "-e", "import assert from 'node:assert/strict'; const fixture = await import(process.argv[1]); assert.equal(await fixture.main(), 0);", join(output, name + ".mjs")];
        const ran = spawnSync(program, args, { cwd: repository, env: environment, encoding: "utf8", timeout: 20_000 });
        assert.ifError(ran.error);
        assert.equal(ran.signal, null, ran.stderr);
        assert.equal(ran.status, 0, ran.stdout + ran.stderr);
        assert.equal(ran.stderr, "");
        assert.equal(ran.stdout, name.includes("effects") ? tick : name === "dependency_order" ? tick + "tick 40 4\n" : name === "concurrency" ? "tick 40 1\n" : "");
        if (target === "posix") {
          const ir = await readFile(join(output, name + ".ll"), "utf8");
          assert.match(ir, /store atomic i8 1, ptr @[^\n]+ release, align 1/);
          assert.match(ir, /load atomic i8, ptr @[^\n]+ acquire, align 1/);
        }
        if (target === "posix" && name === "effects") {
          for (const configured of ["", "0", "invalid"]) {
            const started = spawnSync(program, [], { env: { ...environment, UNO_STACK_SIZE: configured }, encoding: "utf8", timeout: 20_000 });
            assert.ifError(started.error);
            assert.equal(started.signal, null, started.stderr);
            assert.equal(started.status, configured === "" ? 0 : 70, started.stdout + started.stderr);
            assert.equal(started.stdout, configured === "" ? tick : "");
            if (configured === "") assert.equal(started.stderr, "");
            else assert.match(started.stderr, /uno startup: invalid UNO_STACK_SIZE/);
            assert.doesNotMatch(started.stderr, /module value read before initialization/);
          }
          console.log("PASS startup empty/invalid stack paths before module initialization");
        }
        if (target === "posix" && ["closure", "imported_closure", "concurrency", "references"].includes(name)) {
          const ir = await readFile(join(output, name + ".ll"), "utf8");
          const sanitizedIr = join(output, name + ".asan.ll");
          await writeFile(sanitizedIr, ir.replace(/^(define [^\n]+) \{$/gm, "$1 sanitize_address {"));
          const sanitized = join(output, name + ".asan");
          const linked = spawnSync(join(llvm, "clang"), ["-O2", "-fsanitize=address", "-fno-omit-frame-pointer", sanitizedIr, join(output, name + ".extern.c"), "-lpthread", "-lutil", "-lm", "-o", sanitized], { env: environment, encoding: "utf8", timeout: 120_000 });
          assert.ifError(linked.error);
          assert.equal(linked.status, 0, linked.stderr);
          const checked = spawnSync(sanitized, [], { env: { ...environment, ASAN_OPTIONS: "detect_leaks=1:halt_on_error=1" }, encoding: "utf8", timeout: 20_000 });
          assert.ifError(checked.error);
          assert.equal(checked.status, 0, checked.stdout + checked.stderr);
          assert.equal(checked.stderr, "");
          console.log(`PASS ASAN module global ${name}`);
        }
        console.log(`PASS ${target} module global ${name}`);
      } catch (error) {
        failures.push(`${target} ${name}: ${error.message}`);
        console.error(`FAIL ${target} module global ${name}: ${error.message}`);
      }
    }
  }
  const rejected = spawnSync(compiler, ["check", "tests/build_programs/module_globals/linear_rejected.uno"], { cwd: repository, env: environment, encoding: "utf8", timeout: 20_000 });
  assert.ifError(rejected.error);
  assert.equal(rejected.status, 1, rejected.stdout + rejected.stderr);
  assert.match(rejected.stderr, /E0421.*module-level let.*linear type/);
  console.log("PASS linear module value rejected before native storage creation");
  const unreadyOutput = join(scratch, "unready");
  const builtUnready = spawnSync(compiler, ["build", "tests/build_programs/module_globals/unready.uno", "--target", "posix", "--out", unreadyOutput], { cwd: repository, env: environment, encoding: "utf8", timeout: 180_000 });
  assert.ifError(builtUnready.error);
  assert.equal(builtUnready.status, 0, builtUnready.stderr);
  const unready = spawnSync(join(unreadyOutput, "unready"), [], { env: environment, encoding: "utf8", timeout: 20_000 });
  assert.ifError(unready.error);
  assert.equal(unready.signal, "SIGABRT", unready.stderr);
  assert.match(unready.stderr, /module value read before initialization: .*unready\.uno::later/);
  console.log("PASS native uninitialized module value reports defining module and binding");
  assert.deepEqual(failures, [], failures.join("\n"));
} finally {
  await rm(scratch, { recursive: true, force: true });
}
