// Inspect and execute real compiler artifacts using the compiler-owned manifest
// identities. Proof-only bindings disappear; their module edges still initialize.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

assert.equal(process.argv.length, 3, "usage: node tests/proof-import-erasure.mjs <compiler-output-directory>");
const output = resolve(process.argv[2]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const fixture = join(repository, "tests/proof/import-erasure");
const manifest = JSON.parse(await readFile(join(output, "uno-web.json"), "utf8"));
assert.equal(manifest.format, "uno-web-v1");
assert.ok(Array.isArray(manifest.modules), "manifest must identify emitted modules");

function artifact({ source }) {
  const matches = manifest.modules.filter((module) => module.source === source);
  assert.equal(matches.length, 1, `manifest must identify exactly one artifact for ${source}`);
  const { output: relative } = matches[0];
  assert.equal(typeof relative, "string");
  const file = resolve(output, relative);
  assert.ok(file.startsWith(`${output}/`), `artifact must be within compiler output: ${relative}`);
  return file;
}

async function emitted({ file }) {
  const source = await readFile(file, "utf8");
  const imports = [...source.matchAll(/^import (?:(.*?) from )?"([^"]+)";$/gm)].map((match) => ({
    binding: match[1] ?? null,
    target: fileURLToPath(new URL(match[2], pathToFileURL(file))),
  }));
  return { source, imports };
}

function requireImport({ module, target, binding }) {
  assert.ok(module.imports.some((item) => item.target === target && item.binding === binding),
    `required import ${binding ?? "<side effect>"} -> ${target} missing`);
}

const entry = artifact({ source: join(fixture, "app.uno") });
const runtime = artifact({ source: join(repository, "tests/proof/mvp-app.uno") });
const law = artifact({ source: join(fixture, "app.laws.uno") });
const proof = artifact({ source: join(fixture, "app.proofs.uno") });
const effect = artifact({ source: join(fixture, "effect.uno") });
assert.equal(resolve(output, manifest.entry), entry, "manifest entry must identify the fixture entry");
const [app, laws, proofs] = await Promise.all([
  emitted({ file: entry }), emitted({ file: law }), emitted({ file: proof }),
]);

requireImport({ module: app, target: runtime, binding: "{ On }" });
requireImport({ module: app, target: runtime, binding: "* as runtimeApp" });
for (const target of [runtime, law, proof, effect]) requireImport({ module: app, target, binding: null });
for (const forbidden of ["proofOnly", "import { Off", "toggleTwice", "lawRoot", "proofRoot"]) {
  assert.ok(!app.source.includes(forbidden), `entry retains proof-only binding ${forbidden}`);
}
requireImport({ module: laws, target: runtime, binding: null });
for (const forbidden of ["proofOnly", "toggleTwice"]) {
  assert.ok(!laws.source.includes(forbidden), `law artifact retains erased declaration ${forbidden}`);
}
requireImport({ module: proofs, target: runtime, binding: null });
requireImport({ module: proofs, target: law, binding: null });
assert.ok(!proofs.source.includes("toggleTwice"), "proof artifact retains its erased declaration");

// Module loading traverses the retained edges through the real runtime; identity
// assertions also prove the named constructor and live alias bind correctly.
const appModule = await import(pathToFileURL(entry));
const runtimeModule = await import(pathToFileURL(runtime));
const effectModule = await import(pathToFileURL(effect));
assert.equal(appModule.main(), 0);
assert.equal(appModule.initial(), runtimeModule.On);
assert.equal(appModule.runtimeToggle(runtimeModule.On), runtimeModule.Off);
assert.equal(appModule.runtimeToggle(runtimeModule.Off), runtimeModule.On);
assert.equal(effectModule.initialized, true);
process.stdout.write("web proof-only import bindings erased; canonical module edges initialized: ok\n");
