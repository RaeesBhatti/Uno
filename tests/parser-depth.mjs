// Preserve the active R-M2-18 and definition-site contracts through real CLI.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { access, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const [compilerArgument, libraryArgument] = process.argv.slice(2);
assert.ok(compilerArgument && libraryArgument, "usage: node tests/parser-depth.mjs <compiler> <library-root>");
const compiler = resolve(compilerArgument);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-parser-depth-"));
const environment = { ...process.env, UNO_LIB: resolve(libraryArgument), UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };
const failures = [];

function invoke(args) {
  const result = spawnSync(compiler, args, { cwd: repository, env: environment, encoding: "utf8", timeout: 30_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `compiler terminated with ${result.signal}: ${args.join(" ")}`);
  return { status: result.status, output: result.stdout + result.stderr };
}
async function check(label, operation) {
  try { await operation(); console.log(`PASS ${label}`); }
  catch (error) { failures.push(`${label}: ${error.message}`); console.error(`FAIL ${label}: ${error.message}`); }
}
async function accept({ name, source }) {
  const path = join(scratch, `${name}.uno`);
  await writeFile(path, source);
  const formatted = invoke(["fmt", path]);
  assert.equal(formatted.status, 0, formatted.output);
  assert.doesNotMatch(formatted.output, /error\[E\d+\]/);
  const once = await readFile(path, "utf8");
  const repeated = invoke(["fmt", "--check", path]);
  assert.equal(repeated.status, 0, repeated.output);
  assert.equal(await readFile(path, "utf8"), once);
}
async function reject({ name, source, diagnostic }) {
  const path = join(scratch, `${name}.uno`);
  await writeFile(path, source);
  for (const args of [["fmt", "--check", path], ["fmt", path], ["check", path]]) {
    const result = invoke(args);
    assert.equal(result.status, 1, result.output);
    assert.match(result.output, new RegExp(`error\\[${diagnostic}\\]`), result.output);
    assert.equal(await readFile(path, "utf8"), source, "rejected source was rewritten");
  }
  for (const target of ["posix", "web"]) {
    const output = join(scratch, `${name}-${target}`);
    const result = invoke(["build", path, "--target", target, "--out", output]);
    assert.equal(result.status, 1, result.output);
    assert.match(result.output, new RegExp(`error\\[${diagnostic}\\]`), result.output);
    await assert.rejects(access(join(output, `${name}${target === "web" ? ".mjs" : ""}`)), "rejected build emitted an entry artifact");
  }
}
const chains = [
  { name: "field", make: (count) => `let x = a${".b".repeat(count)}\n` },
  { name: "binary", make: (count) => `let x = 1${" + 1".repeat(count)}\n` },
  { name: "pipe", make: (count) => `let x = a${" |> f".repeat(count)}\n` },
  { name: "elseIf", make: (count) => `function f(unused: Int): Int {\n  unused\n  let value = if (condition) { 1 }${" else if (condition) { 1 }".repeat(count)} else { 2 }\n  value\n}\n` },
];
try {
  for (const chain of chains) {
    await check(`${chain.name} accepts 100`, () => accept({ name: `${chain.name}100`, source: chain.make(100) }));
    await check(`${chain.name} rejects 600`, () => reject({ name: `${chain.name}600`, source: chain.make(600), diagnostic: "E0024" }));
  }
  await check("parentheses accepts 499", () => accept({ name: "parentheses499", source: `let x = ${"(".repeat(499)}0${")".repeat(499)}\n` }));
  await check("parentheses rejects 500", () => reject({ name: "parentheses500", source: `let x = ${"(".repeat(500)}0${")".repeat(500)}\n`, diagnostic: "E0024" }));
  await check("extern wildcard rejects at definition", () => reject({ name: "externWildcard", source: 'extern "m" { function f(_: Int): Int }\n', diagnostic: "E0011" }));
  await check("extern nullary signature remains legal", () => accept({ name: "externNullary", source: 'extern "m" { function f(): Int }\n' }));
  await check("anonymous function type parameters remain legal", () => accept({ name: "anonymousFunction", source: 'function apply(operation: (Int) => Int, value: Int): Int { return operation(value) }\n' }));
  if (failures.length) throw new Error(`${failures.length} parser contract failures:\n${failures.join("\n")}`);
  console.log("parser depth and extern binder contracts: ok");
} finally { await rm(scratch, { recursive: true, force: true }); }
