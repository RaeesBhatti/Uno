import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/formatter-semantics.mjs <compiler> <library>");
const compiler = resolve(process.argv[2]), library = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const fixtures = join(repository, "tests/fixtures/formatter");
const scratch = await mkdtemp(join(tmpdir(), "uno-formatter-semantics-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };
const failures = [];

function run({ command, args, expected }) {
  const result = spawnSync(command, args, {
    cwd: repository, env: environment, encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null);
  assert.equal(result.status, expected, `${command} ${args.join(" ")}\n${result.stdout}\n${result.stderr}`);
  return result;
}

try {
  for (const fixture of (await readdir(fixtures)).sort()) {
    const name = fixture.slice(0, -4);
    try {
      const source = await readFile(join(fixtures, fixture), "utf8");
      const path = join(scratch, fixture);
      await writeFile(path, source);
      const invalid = name === "wrong-label" || name === "binding-syntax";
      run({ command: compiler, args: ["check", path], expected: invalid ? 1 : 0 });
      run({ command: compiler, args: ["fmt", path], expected: 0 });
      const formatted = await readFile(path, "utf8");
      run({ command: compiler, args: ["check", path], expected: invalid ? 1 : 0 });
      if (name === "wrong-label") assert.match(formatted, /outer\(wrong: inner\(wrong: 0\)\)/);
      if (name === "binding-syntax") {
        // Syntax fixtures intentionally contain unresolved names; check must
        // continue rejecting them, while the real parser preserves grouping.
        for (const expression of ["(a ?? b) ?? c", "a ?? b ?? c", "a == (b < c)",
          "a < (b == c)", "(a ? b : c) ? d : e", "(!a).field", "(try a).field",
          "a ? b |> f : c", "(return a) + b", "(produce a) + b"])
          assert.ok(formatted.includes(expression), expression + "\n" + formatted);
      }
      if (name === "nested-match") {
        assert.match(formatted, /=> \(match /, "nested compact arms require a grouping boundary");
        assert.match(formatted, /match \(match /, "a nested compact subject requires a grouping boundary");
      }
      if (name === "record-keys") {
        for (const key of ['"second-key":', '"return":', '"Upper":', '"snowman ☃":', '"quote\\"key":', '"\\u{D}":'])
          assert.ok(formatted.includes(key), key + "\n" + formatted);
      }
      if (name === "string-cr") assert.doesNotMatch(formatted, /\r/, "cooked CR needs a valid Uno escape");
      if (name === "comments") {
        assert.match(formatted, /export function main\(\): Int \{/, "comments must not bypass layout");
        for (const payload of ["// leading payload  ", "// opener payload  ", "// operand payload  "])
          assert.equal(formatted.split(payload).length - 1, 1, "comment payload preserved exactly once");
        assert.match(formatted, /return 0 \/\/ operand payload  \n\}/, "closer stays after the line comment");
      }
      if (name === "literal-comment-marker") {
        assert.match(formatted, /export function main\(\): Int \{\n/, "literal contents must not bypass layout");
        assert.ok(formatted.includes('"https://example.invalid/"'));
      }
      if (name.startsWith("dictionary")) assert.match(formatted, /dict\.from\(entries:/);
      if (name === "lambda-call") assert.doesNotMatch(formatted, /\|>/);
      run({ command: compiler, args: ["fmt", "--check", path], expected: 0 });
      assert.equal(await readFile(path, "utf8"), formatted);

      // Formatting checks values, not optimization; use the fast native profile.
      // Strings are checked through the native emitter. Original templates also
      // expose an independent JS encoding defect, so JS acceptance is no oracle.
      if (!invalid && !["template-dollar", "template-tick"].includes(name)) {
        const original = join(scratch, `${name}-original.uno`);
        await writeFile(original, source);
        for (const [input, binary] of [[original, `${name}-original`], [path, name]]) {
          const output = join(scratch, binary + "-build");
          run({ command: compiler, args: ["build", input, "--target", "posix", "--native-profile", "fast", "--out", output], expected: 0 });
          run({ command: join(output, binary), args: [], expected: 0 });
        }
      }
      console.log(`PASS ${name}`);
    } catch (error) {
      failures.push(`${name}: ${error.message}`);
      console.error(`FAIL ${name}: ${error.message}`);
    }
  }
  assert.deepEqual(failures, [], failures.join("\n\n"));
  console.log("PASS formatter semantics: checked meaning, cooked template values, explicit labels, idempotence");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
