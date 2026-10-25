// Exercise the real lexical boundary and original source coordinates.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const [compilerArgument, libraryArgument] = process.argv.slice(2);
assert.ok(compilerArgument && libraryArgument, "usage: node tests/lexer-source-positions.mjs <compiler> <library-root>");
const compiler = resolve(compilerArgument);
const scratch = await mkdtemp(join(tmpdir(), "uno-lexer-positions-"));
const environment = { ...process.env, UNO_LIB: resolve(libraryArgument), UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };
function invoke({ command, args, status }) {
  const result = spawnSync(command, args, { env: environment, encoding: "utf8", timeout: 30_000, maxBuffer: 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, result.stderr);
  assert.equal(result.status, status, `${command} ${args.join(" ")}\n${result.stdout}\n${result.stderr}`);
  return result.stdout + result.stderr;
}
try {
  for (const [name, source] of [
    ["bom", "\uFEFFexport function main(): Int { return 0 }\n"],
    ["crlf", "export function main(): Int {\r\n  return 0\r\n}\r\n"],
    ["bom-shebang-crlf", "\uFEFF#!/usr/bin/env uno\r\nexport function main(): Int { return 0 }\r\n"],
    ["nested-template-braces", 'export function main(): Int {\n  let value = `head${`inner${`}}`}`}`\n  value\n  return 0\n}\n'],
    ["hole-comment-closer", 'export function main(): Int {\n  let value = `head${1 // } stays inside the comment\n}`\n  value\n  return 0\n}\n'],
  ]) {
    const path = join(scratch, `${name}.uno`);
    await writeFile(path, source);
    invoke({ command: compiler, args: ["check", path], status: 0 });
  }
  for (const [name, source, line, column] of [
    ["hole", 'let value = `head${@}`\n', 1, 20],
    ["nested-hole", 'let value = `head${`inner${@}`}`\n', 1, 28],
    ["multiline-hole", 'let value = `head${\n  @\n}`\n', 2, 3],
    ["unicode-hole", 'let value = `😀${@}`\n', 1, 17],
    ["interior-bom", 'let value = 1\n\uFEFF', 2, 1],
    ["lone-cr", 'let value = 1\r', 1, 14],
    ["plain-lone-cr", 'let value = "a\rb"\n', 1, 15],
    ["template-lone-cr", 'let value = `a\rb`\n', 1, 15],
  ]) {
    const path = join(scratch, `${name}.uno`);
    await writeFile(path, source);
    for (const args of [["check", path], ["fmt", "--check", path], ["fmt", path]]) {
      const output = invoke({ command: compiler, args, status: 1 });
      assert.ok(output.includes(`${path}:${line}:${column}: error[E0001]`), output);
      assert.equal(await readFile(path, "utf8"), source, "lexical rejection rewrote the source");
    }
  }
  const source = 'export function main(): Int {\n  return `alpha\r\nbeta` == "alpha\\nbeta" ? 0 : 1\n}\n';
  const path = join(scratch, "template-crlf.uno");
  const output = join(scratch, "native");
  await writeFile(path, source);
  invoke({ command: compiler, args: ["build", path, "--target", "posix", "--out", output], status: 0 });
  invoke({ command: join(output, "template-crlf"), args: [], status: 0 });
  console.log("lexer source positions, BOM, CRLF, and template cooking: ok");
} finally { await rm(scratch, { recursive: true, force: true }); }
