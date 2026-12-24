// Compile production Uno control flow, then execute normal and ASAN artifacts.
// Usage: node tests/native-tail-control.mjs <uno> <llvm-bin-directory> <library>
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, writeFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/native-tail-control.mjs <uno> <llvm-bin-directory> <library>");
const compiler = resolve(process.argv[2]);
const llvm = resolve(process.argv[3]);
const library = resolve(process.argv[4]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-tail-"));
const environment = {
  ...process.env,
  UNO_LIB: library,
  UNO_STACK_SIZE: "67108864",
  UNO_MAX_HEAP_BYTES: "402653184",
  UNO_OPT_BIN: join(llvm, "opt"),
  UNO_CLANG_BIN: join(llvm, "clang"),
  CPATH: resolve(llvm, "../include"),
};
const modes = ["scalar", "mutual", "owned", "closure", "arity", "closure-wide", "argument-error", "borrow"];

function run({ program, arguments: args, environment: env, timeout }) {
  const result = spawnSync(program, args, { cwd: repository, env, encoding: "utf8", timeout, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `${program} terminated by ${result.signal}:\n${result.stderr}`);
  assert.equal(result.status, 0, `${program} exit=${result.status}:\n${result.stdout}\n${result.stderr}`);
  return result;
}

try {
  run({ program: compiler, arguments: ["build", "tests/build_programs/native_tail_control.uno", "--target", "posix", "--out", scratch], environment, timeout: 180_000 });
  const executable = join(scratch, "native_tail_control");
  const irPath = join(scratch, "native_tail_control.ll");
  const ir = await readFile(irPath, "utf8");
  assert.match(ir, /define hidden tailcc %UnoVal @own\./);
  assert.match(ir, /musttail call tailcc %UnoVal @own\./);
  assert.match(ir, /musttail call tailcc %UnoVal %t\d+/);
  for (const line of ir.matchAll(/^\s*%\w+ = musttail call tailcc [^\n]+\n([^\n]+)/gm)) {
    assert.match(line[1], /^\s*ret %UnoVal /, "tail transfer must immediately return");
  }
  for (const mode of modes) {
    const result = run({ program: executable, arguments: [], environment: { ...environment, UNO_TAIL_PROBE: mode }, timeout: 120_000 });
    assert.equal(result.stderr, "", result.stderr);
    assert.match(result.stdout, new RegExp(`PASS native tail ${mode} 1000000`));
    process.stdout.write(result.stdout);
  }
  // Both targets consume the checker's canonical source-order binding.
  for (const name of ["call_argument_order", "call_argument_evaluation"]) {
    const nativeOutput = join(scratch, name + "-native");
    const webOutput = join(scratch, name + "-web");
    for (const [target, output] of [["posix", nativeOutput], ["web", webOutput]]) {
      run({ program: compiler, arguments: ["build", `tests/build_programs/${name}.uno`, "--target", target, "--out", output], environment, timeout: 180_000 });
    }
    if (name === "call_argument_order") {
      run({ program: join(nativeOutput, name), arguments: [], environment, timeout: 10_000 });
      run({ program: process.execPath, arguments: ["--input-type=module", "-e", "import assert from 'node:assert/strict'; const fixture = await import(process.argv[1]); assert.equal(await fixture.main(), 0);", join(webOutput, name + ".mjs")], environment, timeout: 10_000 });
    } else {
      const native = spawnSync(join(nativeOutput, name), [], { cwd: repository, env: environment, encoding: "utf8", timeout: 10_000, maxBuffer: 1024 * 1024 });
      assert.ifError(native.error);
      assert.equal(native.status, 1, native.stderr);
      assert.match(native.stderr, /SOURCE_LAST/);
      assert.doesNotMatch(native.stderr, /SOURCE_FIRST/);
      run({ program: process.execPath, arguments: ["--input-type=module", "-e", "import assert from 'node:assert/strict'; const fixture = await import(process.argv[1]); const logged = []; console.error = (text) => logged.push(String(text)); assert.equal(await fixture.main(), 1); assert.equal(logged.length, 1); assert.match(logged[0], /SOURCE_LAST/);", join(webOutput, name + ".mjs")], environment, timeout: 10_000 });
    }
  }
  console.log("PASS native/web reversed named calls and source evaluation order");
  // LLVM input has no Clang frontend to add sanitizer attributes. Instrument
  // the actual emitted functions, preserving their calling convention/IR.
  const sanitizedIr = join(scratch, "native_tail_control.asan.ll");
  await writeFile(sanitizedIr, ir.replace(/^(define [^\n]+) \{$/gm, "$1 sanitize_address {"));
  run({ program: join(llvm, "opt"), arguments: ["-passes=verify", "-disable-output", sanitizedIr], environment, timeout: 120_000 });
  const sanitized = join(scratch, "native_tail_control.asan");
  run({ program: join(llvm, "clang"), arguments: ["-O2", "-fsanitize=address", "-fno-omit-frame-pointer", sanitizedIr, join(scratch, "native_tail_control.extern.c"), "-lpthread", "-lutil", "-lm", "-o", sanitized], environment, timeout: 120_000 });
  for (const mode of modes) {
    const result = run({ program: sanitized, arguments: [], environment: { ...environment, UNO_TAIL_PROBE: mode, ASAN_OPTIONS: "detect_leaks=1:halt_on_error=1" }, timeout: 120_000 });
    assert.equal(result.stderr, "", result.stderr);
    assert.match(result.stdout, new RegExp(`PASS native tail ${mode} 1000000`));
    process.stdout.write(`ASAN ${result.stdout}`);
  }
} finally {
  await rm(scratch, { recursive: true, force: true });
}
