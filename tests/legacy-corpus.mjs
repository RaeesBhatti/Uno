// Preserve the Rust-era fixture contracts through the real compiler CLI.
// Expectations are reviewed data, never generated from the compiler under test.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFile, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/legacy-corpus.mjs <compiler> <library-root>");
assert.ok(process.argv[2].length > 0 && process.argv[3].length > 0, "compiler and library-root must not be empty");
const compiler = resolve(process.argv[2]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const environment = {
  ...process.env,
  UNO_LIB: resolve(process.argv[3]),
  UNO_MAX_HEAP_BYTES: "402653184",
  UNO_STACK_SIZE: "67108864",
};
const manifest = JSON.parse(await readFile(join(repository, "tests/fixtures/legacy-corpus.json"), "utf8"));
assert.deepEqual(Object.keys(manifest).sort(), ["cases", "version"]);
assert.equal(manifest.version, 1);
assert.ok(Array.isArray(manifest.cases) && manifest.cases.length > 0);
const files = new Set();
const acceptedKinds = new Set(["check-accept", "web-module-accept", "web-program-accept"]);
for (const entry of manifest.cases) {
  assert.deepEqual(Object.keys(entry).sort(), ["authority", "diagnostics", "file", "kind"]);
  assert.match(entry.file, /^tests\/(?:corpus\/(?:ok|err)|e2e\/(?:positive|negative)|fixtures)\/[A-Za-z0-9_/]+\.uno$/);
  assert.ok(!files.has(entry.file), `duplicate fixture: ${entry.file}`);
  files.add(entry.file);
  assert.ok(acceptedKinds.has(entry.kind) || ["syntax-reject", "check-reject"].includes(entry.kind), entry.file);
  assert.ok(typeof entry.authority === "string" && entry.authority.length > 0, entry.file);
  assert.ok(Array.isArray(entry.diagnostics), entry.file);
  assert.equal(new Set(entry.diagnostics).size, entry.diagnostics.length, entry.file);
  for (const diagnostic of entry.diagnostics) assert.match(diagnostic, /^E\d{4}$/);
  assert.equal(entry.diagnostics.length === 0, acceptedKinds.has(entry.kind), entry.file);
}

// New fixtures in these inventories must have an explicit classification.
for (const directory of ["tests/corpus/ok", "tests/corpus/err", "tests/e2e/positive", "tests/e2e/negative"]) {
  for (const name of await readdir(join(repository, directory))) {
    if (name.endsWith(".uno")) assert.ok(files.has(`${directory}/${name}`), `unclassified fixture: ${directory}/${name}`);
  }
}
for (const name of await readdir(join(repository, "tests/fixtures"))) {
  if (name.startsWith("spec") && name.endsWith(".uno")) assert.ok(files.has(`tests/fixtures/${name}`), `unclassified spec: ${name}`);
}

const scratch = await mkdtemp(join(tmpdir(), "uno-legacy-corpus-"));
const failures = [];
let passed = 0;

function invoke({ args, status, diagnostics }) {
  const result = spawnSync(compiler, args, {
    cwd: repository, env: environment, encoding: "utf8", timeout: 30_000,
    maxBuffer: 4 * 1024 * 1024,
  });
  const context = `${args.join(" ")}\n${result.stdout}\n${result.stderr}`;
  assert.ifError(result.error);
  assert.equal(result.signal, null, `compiler terminated by ${result.signal}: ${context}`);
  assert.equal(result.status, status, context);
  const output = `${result.stdout}\n${result.stderr}`;
  for (const diagnostic of diagnostics) assert.ok(output.includes(`error[${diagnostic}]`), `missing ${diagnostic}: ${context}`);
  if (status === 0) assert.doesNotMatch(output, /error\[E\d{4}\]/, context);
  return output;
}

async function verify({ label, run }) {
  try {
    await run();
    passed += 1;
    console.log(`PASS ${label}`);
  } catch (error) {
    failures.push(label);
    process.stderr.write(`FAIL ${label}: ${error.stack}\n`);
  }
}

try {
  // Pin the CLI's actual 0/1/2 contract independently from fixture filenames.
  const missing = join(scratch, "missing.uno");
  const invalidUtf8 = join(scratch, "invalid-utf8.uno");
  await writeFile(invalidUtf8, Buffer.from([0xff, 0xfe]));
  for (const args of [[], ["unknown-command"], ["check"], ["fmt"], ["build"], ["check", missing], ["fmt", missing], ["fmt", "--check", missing], ["build", missing, "--out", join(scratch, "missing-output"), "--target", "web"], ["check", invalidUtf8], ["fmt", invalidUtf8]]) {
    await verify({ label: `CLI exit 2: ${args.join(" ")}`, run: async () => {
      const output = invoke({ args, status: 2, diagnostics: [] });
      assert.match(output, /usage:|error(?::|\[)|uno (?:check|build): cannot read source root/, args.join(" "));
    } });
  }

  for (let index = 0; index < manifest.cases.length; index += 1) {
    const { file, kind, diagnostics } = manifest.cases[index];
    const original = join(repository, file);
    const fixtureDirectory = join(scratch, String(index));
    await mkdir(fixtureDirectory);
    const copy = join(fixtureDirectory, "source.uno");
    await copyFile(original, copy);
    const bytes = await readFile(copy);

    await verify({ label: `${file}: syntax and formatting`, run: async () => {
      if (kind === "syntax-reject") {
        for (const args of [["fmt", "--check", copy], ["fmt", copy]]) {
          invoke({ args, status: 1, diagnostics });
          assert.deepEqual(await readFile(copy), bytes, `${file}: rejected formatting changed bytes`);
        }
      } else {
        // Formatting success must follow actual lex/parse validation. Check the
        // formatted result again to pin convergence without trusting old layout.
        invoke({ args: ["fmt", copy], status: 0, diagnostics: [] });
        const formatted = await readFile(copy);
        invoke({ args: ["fmt", "--check", copy], status: 0, diagnostics: [] });
        invoke({ args: ["fmt", copy], status: 0, diagnostics: [] });
        assert.deepEqual(await readFile(copy), formatted, `${file}: formatter is not idempotent`);
      }
    } });

    await verify({ label: `${file}: check`, run: async () => {
      invoke({ args: ["check", original], status: acceptedKinds.has(kind) ? 0 : 1, diagnostics });
    } });

    if (kind === "web-module-accept" || kind === "web-program-accept") {
      await verify({ label: `${file}: emitted web artifact and execution`, run: async () => {
        const output = join(fixtureDirectory, "accepted-web");
        invoke({ args: ["build", original, "--out", output, "--target", "web"], status: 0, diagnostics: [] });
        const entry = join(output, `${basename(file, ".uno")}.mjs`);
        assert.ok((await readFile(entry)).length > 0, `${file}: missing emitted entry`);
        assert.ok((await readFile(join(output, "runtime/uno_runtime.mjs"))).length > 0, `${file}: missing emitted runtime`);
        if (kind === "web-program-accept") {
          const result = spawnSync("node", [join(repository, "tests/web-esm-runner.mjs"), entry], {
            cwd: repository, env: environment, encoding: "utf8", timeout: 30_000, maxBuffer: 4 * 1024 * 1024,
          });
          assert.ifError(result.error);
          assert.equal(result.signal, null, `${file}: web execution terminated by ${result.signal}`);
          assert.equal(result.status, 0, `${file}: emitted main failed\n${result.stdout}\n${result.stderr}`);
        }
      } });
    } else if (!acceptedKinds.has(kind)) {
      for (const target of ["posix", "web"]) {
        await verify({ label: `${file}: ${target} rejected build writes nothing`, run: async () => {
          const output = join(fixtureDirectory, target);
          await mkdir(output);
          const marker = Buffer.from("existing output must survive rejection\n");
          await writeFile(join(output, "marker"), marker);
          invoke({ args: ["build", original, "--out", output, "--target", target], status: 1, diagnostics });
          assert.deepEqual(await readdir(output), ["marker"], `${file}: ${target} emitted artifacts on rejection`);
          assert.deepEqual(await readFile(join(output, "marker")), marker, `${file}: ${target} changed existing output`);
        } });
      }
    }
    assert.deepEqual(await readFile(original), bytes, `${file}: immutable source fixture changed`);
  }
  process.stdout.write(`legacy corpus: ${passed} obligations passed; ${failures.length} failed across ${manifest.cases.length} reviewed fixtures\n`);
  assert.equal(failures.length, 0, `legacy fixture obligations failed: ${failures.join(", ")}`);
} finally {
  await rm(scratch, { recursive: true, force: true });
}
