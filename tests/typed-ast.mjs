// Real compiler and production lexer/parser coverage for AST entry ownership.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const [compilerArgument, libraryArgument] = process.argv.slice(2);
assert.ok(compilerArgument && libraryArgument, "usage: node tests/typed-ast.mjs <compiler> <library-root>");
const compiler = resolve(compilerArgument);
const library = resolve(libraryArgument);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-typed-ast-"));
const environment = {
  ...process.env,
  UNO_LIB: library,
  UNO_STACK_SIZE: "67108864",
  UNO_MAX_HEAP_BYTES: "402653184",
};

function run({ command, args, expected }) {
  const result = spawnSync(command, args, {
    cwd: repository,
    env: environment,
    encoding: "utf8",
    timeout: 120_000,
    maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.status, expected, `${command} ${args.join(" ")}\n${result.stdout}\n${result.stderr}`);
  return result.stdout + result.stderr;
}

try {
  for (const name of ["typed_ast_contract", "adt_tag_field"]) {
    const fixture = `tests/build_programs/${name}.uno`;
    for (const target of ["posix", "web"]) {
      const output = join(scratch, `${name}-${target}`);
      run({ command: compiler, args: ["build", fixture, "--target", target, "--out", output], expected: 0 });
      if (target === "posix") {
        run({ command: join(output, name), args: [], expected: 0 });
      } else {
        run({ command: process.execPath, args: ["tests/web-esm-runner.mjs", join(output, `${name}.mjs`)], expected: 0 });
      }
    }
  }

  const astPath = join(repository, "src/ast.uno");
  const rejected = [
    {
      name: "argument_missing_value",
      source: `import { LabeledValue } from "file:${astPath}"\nexport function main(): Int {\n  let argument = LabeledValue(label: None)\n  argument\n  return 0\n}\n`,
      diagnostic: /E0712.*missing label `value`/s,
    },
    {
      name: "field_missing_value",
      source: `import { NamedValue } from "file:${astPath}"\nexport function main(): Int {\n  let field = NamedValue(name: "field")\n  field\n  return 0\n}\n`,
      diagnostic: /E0712.*missing label `value`/s,
    },
    {
      name: "interpolation_missing_text",
      source: `import { TemplateInterpolation, EInt } from "file:${astPath}"\nimport { Span } from "file:${join(repository, "src/diag.uno")}"\nexport function main(): Int {\n  let interpolation = TemplateInterpolation(value: EInt(value: 1, span: Span(start: 0, end: 1)))\n  interpolation\n  return 0\n}\n`,
      diagnostic: /E0712.*missing label `followingText`/s,
    },
    {
      name: "forged_resolved_pattern",
      source: `import { ResolvedConstructorPattern, NamedValue } from "file:${astPath}"\nexport function main(): Int {\n  let forged = ResolvedConstructorPattern(layout: NamedValue(name: "Pair", value: [Some("left")]), fields: [])\n  forged\n  return 0\n}\n`,
      diagnostic: /private/i,
    },
  ];
  for (const test of rejected) {
    const path = join(scratch, `${test.name}.uno`);
    await writeFile(path, test.source);
    const output = run({ command: compiler, args: ["check", path], expected: 1 });
    assert.match(output, test.diagnostic, `${test.name} rejected for the wrong reason`);
  }
  process.stdout.write("typed AST entries and validated constructor layouts: ok\n");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
