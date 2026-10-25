// The real compiler must select lexical declaration dependencies before writes.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, readdir, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/web-declaration-ownership.mjs <uno> <library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-web-declaration-ownership-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function compile({ source, output }) {
  const result = spawnSync(compiler, ["build", source, "--target", "web", "--out", output], {
    cwd: repository, env: environment, encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null, result.stdout + result.stderr);
  return result;
}

async function artifactText({ directory }) {
  const entries = await readdir(directory, { withFileTypes: true });
  return (await Promise.all(entries.map(async (entry) => {
    const path = join(directory, entry.name);
    return entry.isDirectory() ? artifactText({ directory: path }) : entry.name.endsWith(".mjs") ? readFile(path, "utf8") : "";
  }))).join("\n");
}

try {
  await writeFile(join(scratch, "effects.mjs"), "let effects = 0; export const touch = () => { effects += 1; }; export const count = () => effects;\n");
  const declarations = `extern "<stdlib.h>" for posix {
  type "int" as CInt(value: Int)
  function "abs" as hostAbs(value: CInt): CInt
}
extern "./effects.mjs" {
  function touch(unused: Int): void
  function count(unused: Int): Int
}
let _ = touch(unused: 0)
function dead(value: Int): Int {
  let CInt(result) = hostAbs(value: CInt(value: value))
  return result
}
function closure(value: Int): Int { return value }
function choose(dead: (Int) => Int): Int { return dead(42) }
`;
  const source = join(scratch, "main.uno");
  await writeFile(source, declarations + `export function main(): Int {
  let captured = (value: Int) => closure(value: value)
  if (count(unused: 0) == 1 && choose(dead: captured) == 42) { return 0 }
  return panic("source globals or lexical private closure dependencies were dropped")
}
`);
  const output = join(scratch, "accepted");
  const built = compile({ source, output });
  assert.equal(built.status, 0, built.stdout + built.stderr);
  const main = await import(pathToFileURL(join(output, "main.mjs")));
  assert.equal(await main.main(), 0);
  const emitted = await readFile(join(output, "main.mjs"), "utf8");
  assert.doesNotMatch(emitted, /hostAbs|function dead\(/, "dead native function body reached web emission");

  await writeFile(source, declarations + "export function main(): Int { return dead(value: -42) }\n");
  const rejectedOutput = join(scratch, "rejected");
  const rejected = compile({ source, output: rejectedOutput });
  assert.equal(rejected.status, 2, rejected.stdout + rejected.stderr);
  assert.match(rejected.stdout + rejected.stderr, /reachable POSIX binding `hostAbs`.*no web implementation/);
  await assert.rejects(stat(rejectedOutput), { code: "ENOENT" });

  const builderSource = join(scratch, "builder.uno");
  await writeFile(builderSource, `import "uno:text_builder" as builder
export function main(): Int {
  let =value = builder.create(maximumBytes: 32, firstAllocationBytes: 8)
  let text = builder.finish(builder: value)
  if (text == "") { return 0 }
  return panic("web text builder did not use its target implementation")
}
`);
  const builderOutput = join(scratch, "builder-output");
  const builderBuilt = compile({ source: builderSource, output: builderOutput });
  assert.equal(builderBuilt.status, 0, builderBuilt.stdout + builderBuilt.stderr);
  const builder = await import(pathToFileURL(join(builderOutput, "builder.mjs")));
  assert.equal(await builder.main(), 0);
  const builderText = await artifactText({ directory: join(builderOutput, "std", "uno") });
  assert.doesNotMatch(builderText, /function (?:allocateFirst|ensureCapacity|discardParts)\(/,
    "native text builder private helpers were emitted for web");
  console.log("web declaration ownership: global effects, lexical shadowing, closure dependencies, native rejection and text builder passed");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
