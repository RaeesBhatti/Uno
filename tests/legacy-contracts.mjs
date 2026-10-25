// Active contracts formerly embedded in the Rust harnesses. These assertions
// follow uno-spec.md and DECISIONS.md R-M2-18 and R-M3-3/4/6/7/9/12.
// Every boundary uses actual compiler processes and actual filesystem objects.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, copyFile, link, lstat, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 5, "usage: node tests/legacy-contracts.mjs <compiler> <library-root> <format|filesystem|diagnostics|depth>");
assert.ok(process.argv[2] && process.argv[3], "compiler and library-root must not be empty");
const compiler = resolve(process.argv[2]);
const group = process.argv[4];
assert.ok(["format", "filesystem", "diagnostics", "depth"].includes(group), `unknown contract group: ${group}`);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const fixtures = join(repository, "tests/fixtures/legacy-contracts");
const scratch = await mkdtemp(join(tmpdir(), "uno-legacy-contracts-"));
const environment = {
  ...process.env, UNO_LIB: resolve(process.argv[3]),
  UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184",
};
const failures = [];
let passed = 0;

function invoke({ args, status, timeoutMilliseconds }) {
  const result = spawnSync(compiler, args, {
    cwd: repository, env: environment, encoding: "utf8", timeout: timeoutMilliseconds,
    killSignal: "SIGKILL", maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `${args.join(" ")} terminated by ${result.signal}`);
  assert.equal(result.status, status, `${args.join(" ")}\n${result.stdout}\n${result.stderr}`);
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

async function copy({ name, directory }) {
  const path = join(directory, `${name}.uno`);
  await copyFile(join(fixtures, `${name}.uno`), path);
  return path;
}

try {
  if (group === "format") {
    const cases = [
      { name: "comment-spacing", validate: (output) => assert.equal(output, "// comment payload  \nexport let answer = 0 // trailing payload  \n") },
      { name: "doc-attachment", validate: (output) => assert.match(output, /^\/\/\/ doc payload  \nexport function answer\(\): Int/) },
      { name: "comment-closer", validate: (output) => {
        assert.equal(output.match(/\/\/ boundary payload  /g)?.length, 1);
        assert.match(output, /\/\/ boundary payload  \n\s*\)/, "a closer must remain after its EOL comment");
      } },
      { name: "record-lambda", validate: (output) => assert.match(output, /=> \(\{ value: x \}\)/, "§2.5 requires record-lambda clarity parentheses") },
      { name: "long-pipeline", validate: (output) => {
        assert.match(output, /\n  \|> /, "§6.4 requires long pipelines to wrap with leading stages");
        for (const line of output.split("\n")) assert.ok(Array.from(line).length <= 100, `R-M3-6 line exceeds 100 scalars: ${line}`);
      } },
      { name: "hex-spelling", validate: (output) => assert.ok(output.includes("0xFF"), "R-M3-9 preserves exact literal carrier spelling") },
      { name: "raw-template-lf", validate: (output) => assert.ok(output.includes("`alpha\nbeta`"), "raw LF carrier bytes must survive") },
      { name: "raw-template-crlf", validate: (output) => assert.ok(output.includes("`alpha\r\nbeta`"), "raw CRLF carrier bytes must survive") },
      ...[
        ["eof-empty", ""], ["eof-whitespace", "\n"], ["eof-bom", "\n"],
        ["eof-comment", "// eof payload\n"], ["eof-doc", "/// unattached payload\n"],
        ["eof-blank", "let x = 1\n\n"], ["eof-many-blanks", "let x = 1\n\n"],
      ].map(([name, expected]) => ({ name, validate: (output) => assert.equal(output, expected, "R-M3-3 canonical EOF and preserved trailing blank") })),
    ];
    for (const { name, validate } of cases) {
      await verify({ name, run: async () => {
        const path = await copy({ name, directory: scratch });
        invoke({ args: ["fmt", path], status: 0, timeoutMilliseconds: 30_000 });
        const formatted = await readFile(path, "utf8");
        validate(formatted);
        invoke({ args: ["fmt", "--check", path], status: 0, timeoutMilliseconds: 30_000 });
        invoke({ args: ["fmt", path], status: 0, timeoutMilliseconds: 30_000 });
        assert.equal(await readFile(path, "utf8"), formatted, "canonical formatting must be byte-idempotent");
      } });
    }
  } else if (group === "filesystem") {
    for (const mode of ["check", "write"]) {
      await verify({ name: `hardlink-${mode}`, run: async () => {
        const directory = join(scratch, `hardlink-${mode}`);
        await mkdir(directory);
        const path = await copy({ name: "filesystem-source", directory });
        const alias = join(directory, "alias.uno");
        await link(path, alias);
        const before = await readFile(path);
        const result = invoke({ args: mode === "check" ? ["fmt", "--check", path] : ["fmt", path], status: 2, timeoutMilliseconds: 3_000 });
        assert.match(result.stderr, /hard links/, "R-M3-4 refusal must identify shared file identity");
        assert.doesNotMatch(result.stdout + result.stderr, /formatted|needs formatting/);
        assert.deepEqual(await readFile(path), before);
        assert.deepEqual(await readFile(alias), before);
        assert.deepEqual((await readdir(directory)).sort(), ["alias.uno", "filesystem-source.uno"]);
      } });
      await verify({ name: `writerless-fifo-${mode}`, run: async () => {
        const path = join(scratch, `writerless-${mode}.fifo`);
        const made = spawnSync("mkfifo", [path], { encoding: "utf8", timeout: 3_000 });
        assert.ifError(made.error);
        assert.equal(made.status, 0, made.stderr);
        assert.ok((await lstat(path)).isFIFO());
        const result = invoke({ args: mode === "check" ? ["fmt", "--check", path] : ["fmt", path], status: 2, timeoutMilliseconds: 3_000 });
        assert.ok(result.stderr.length > 0, "non-regular input refusal must explain the I/O failure");
        assert.ok((await lstat(path)).isFIFO(), "refusal must not replace the FIFO");
      } });
    }
    await verify({ name: "atomic-permissions", run: async () => {
      const directory = join(scratch, "atomic");
      await mkdir(directory);
      const path = await copy({ name: "filesystem-source", directory });
      await chmod(path, 0o440);
      const before = await lstat(path);
      invoke({ args: ["fmt", path], status: 0, timeoutMilliseconds: 30_000 });
      const after = await lstat(path);
      assert.equal(after.mode & 0o7777, before.mode & 0o7777, "replacement must preserve captured permissions");
      assert.ok(after.dev !== before.dev || after.ino !== before.ino, "R-M3-12 formatting must replace atomically, not mutate the loaded inode");
      assert.equal(await readFile(path, "utf8"), "export function main(): Int {\n  return 0\n}\n");
      assert.deepEqual(await readdir(directory), ["filesystem-source.uno"], "replacement must not leak temporary files");
    } });
  } else if (group === "diagnostics") {
    await verify({ name: "unicode-code-point-position", run: async () => {
      const path = join(fixtures, "lexical-unicode.uno");
      const result = invoke({ args: ["check", path], status: 1, timeoutMilliseconds: 30_000 });
      assert.ok(result.stderr.includes(`${path}:1:24: error[E0001]`), `coordinates must count Unicode scalars, including astral text: ${result.stderr}`);
      assert.ok(Buffer.byteLength(result.stderr) < 4_000, "a source error must render bounded context");
    } });
    await verify({ name: "escaped-control-diagnostics", run: async () => {
      const result = invoke({ args: ["check", join(fixtures, "lexical-controls.uno")], status: 1, timeoutMilliseconds: 30_000 });
      assert.match(result.stderr, /error\[E0001\]/);
      assert.doesNotMatch(result.stderr, /[\u0000-\u0008\u000B-\u001F\u007F\u202A-\u202E\u2066-\u2069]/u, "diagnostics must not echo invisible controls");
      assert.ok(Buffer.byteLength(result.stderr) < 4_000);
    } });
    await verify({ name: "render-budget", run: async () => {
      const result = invoke({ args: ["check", join(fixtures, "lexical-budget.uno")], status: 1, timeoutMilliseconds: 30_000 });
      assert.equal(result.stderr.match(/error\[E0001\]/g)?.length, 20, "R-M3-11 displays the first 20 errors");
      assert.match(result.stderr, /\.\.\. and 5 more errors/);
      assert.match(result.stderr, /25 error\(s\)/);
    } });
  } else if (group === "depth") {
    for (const name of ["postfix-field", "infix-binary", "infix-pipe", "else-if"]) {
      for (const depth of [100, 600]) {
        await verify({ name: `${name}-${depth}`, run: async () => {
          const path = await copy({ name: `depth-${name}-${depth}`, directory: scratch });
          if (depth === 100) {
            invoke({ args: ["fmt", path], status: 0, timeoutMilliseconds: 10_000 });
          } else {
            const before = await readFile(path);
            for (const args of [["fmt", "--check", path], ["fmt", path], ["check", path]]) {
              const result = invoke({ args, status: 1, timeoutMilliseconds: 10_000 });
              assert.match(result.stderr, /error\[E0024\]/, "all nested AST links share R-M2-18's 500-depth limit");
              assert.ok(Buffer.byteLength(result.stderr) < 4_000, "depth rejection must not dump the deep source");
              assert.deepEqual(await readFile(path), before, "depth rejection must preserve exact source bytes");
            }
            for (const target of ["posix", "web"]) {
              const output = join(scratch, `${name}-${target}`);
              await mkdir(output);
              await writeFile(join(output, "marker"), "preserve existing output\n");
              const result = invoke({ args: ["build", path, "--target", target, "--out", output], status: 1, timeoutMilliseconds: 10_000 });
              assert.match(result.stderr, /error\[E0024\]/);
              assert.deepEqual(await readdir(output), ["marker"], "depth rejection must not emit runtime, native or web artifacts");
              assert.equal(await readFile(join(output, "marker"), "utf8"), "preserve existing output\n");
            }
          }
        } });
      }
    }
  }
  process.stdout.write(`legacy contracts/${group}: ${passed} passed; ${failures.length} failed\n`);
  assert.equal(failures.length, 0, `active ${group} contracts failed: ${failures.join(", ")}`);
} finally {
  await rm(scratch, { recursive: true, force: true });
}
