// Real compiler boundary: rejected dependencies create no output directory;
// accepted declarations produce manifest artifacts that the real packager uses.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, mkdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { assembleWeb } from "../packages/dev/web.mjs";

assert.equal(process.argv.length, 4, "usage: node tests/web-extern-contract.mjs <uno> <library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-web-extern-contract-"));
const source = join(scratch, "source", "app");
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function compile({ path, output }) {
  const result = spawnSync(compiler, ["build", path, "--target", "web", "--out", output], {
    cwd: repository, env: environment, encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null);
  return result;
}

try {
  await mkdir(source, { recursive: true });
  await mkdir(join(scratch, "source", "shared"));
  await writeFile(join(scratch, "source", "shared", "value.mjs"), "export const value = () => 42;\n");
  const entry = join(source, "main.uno");
  const unsupported = ["../shared/value.mjs", "value-package", join(scratch, "source", "shared", "value.mjs"),
    "https://example.invalid/value.mjs", "//example.invalid/value.mjs", "node:fs", "rt:uno/unknown",
    "./vendor/../value.mjs", "./value.mjs?query", "./value.mjs#fragment", "./value%2emjs", "./value\\x.mjs", "./", ""];
  for (const [index, specifier] of unsupported.entries()) {
    for (const kind of ["declaration", "implementation"]) {
      const declaration = kind === "declaration"
        ? `extern ${JSON.stringify(specifier)} { function value(unused: Int): Int }`
        : `function value(unused: Int): Int { return unused }\nextern ${JSON.stringify(specifier)} for web implements { value }`;
      await writeFile(entry, declaration + "\nexport function main(): Int { return value(unused: 0) }\n");
      const output = join(scratch, `rejected-${index}-${kind}`);
      const result = compile({ path: entry, output });
      assert.notEqual(result.status, 0, `${specifier}/${kind}: unsupported extern must reject before output creation\n${result.stdout}\n${result.stderr}`);
      assert.match(result.stderr, /web extern|extern specifier/);
      await assert.rejects(stat(output), { code: "ENOENT" }, "rejection must not create even the output directory");
    }
  }

  await writeFile(entry, 'extern "./missing.mjs" { function value(unused: Int): Int }\nexport function main(): Int { return value(unused: 0) }\n');
  const missing = compile({ path: entry, output: join(scratch, "missing-output") });
  assert.notEqual(missing.status, 0);
  assert.match(missing.stderr, /missing\.mjs/);
  await assert.rejects(stat(join(scratch, "missing-output")), { code: "ENOENT" });

  await mkdir(join(source, "vendor"));
  await writeFile(join(source, "vendor", "nested.mjs"), "export const answer = 42;\n");
  await writeFile(join(source, "vendor", "value.mjs"), 'import { answer } from "./nested.mjs"; export const value = () => answer;\n');
  await writeFile(entry, 'extern "./vendor/value.mjs" { function value(unused: Int): Int }\nexport function main(): Int { return value(unused: 0) }\n');
  const output = join(scratch, "accepted");
  const accepted = compile({ path: entry, output });
  assert.equal(accepted.status, 0, accepted.stdout + accepted.stderr);
  const manifest = JSON.parse(await readFile(join(output, "uno-web.json"), "utf8"));
  assert.ok(manifest.externs.some((row) => row.source === join(source, "vendor", "value.mjs")));
  for (const artifact of manifest.externs) assert.ok((await stat(join(output, artifact.output))).isFile());
  const assembled = await assembleWeb({ manifestPath: join(output, "uno-web.json"), outputDir: join(scratch, "deploy"), entryOutput: "app.mjs", target: ["es2022"] });
  assert.equal(await (await import(pathToFileURL(assembled.entry))).main(), 42);
  assert.ok(assembled.inputs.some((input) => input.endsWith("vendor/nested.mjs")));
  await writeFile(entry, 'function value(unused: Int): Int { return unused }\nextern "./vendor/value.mjs" for web implements { value }\nexport function main(): Int { return value(unused: 0) }\n');
  const overrideOutput = join(scratch, "override");
  const override = compile({ path: entry, output: overrideOutput });
  assert.equal(override.status, 0, override.stdout + override.stderr);
  const overridePackage = await assembleWeb({ manifestPath: join(overrideOutput, "uno-web.json"), outputDir: join(scratch, "override-deploy"), entryOutput: "app.mjs", target: ["es2022"] });
  assert.equal(await (await import(pathToFileURL(overridePackage.entry))).main(), 42);
  console.log(`PASS ${unsupported.length * 2} unsupported declaration/implementation externs plus missing source reject without outputs; normalized ./ dependencies manifest, copy and package with transitive modules`);
} finally {
  await rm(scratch, { recursive: true, force: true });
}
