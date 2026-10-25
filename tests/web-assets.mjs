import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cp, mkdtemp, mkdir, rm, symlink, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { assembleWeb } from "../packages/dev/web.mjs";

const repository = fileURLToPath(new URL("..", import.meta.url));

async function fixture(t) {
  const root = await mkdtemp(path.join(os.tmpdir(), "uno-web-assets-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const compiler = path.join(root, "compiler");
  const source = path.join(root, "source");
  const library = path.join(root, "lib");
  for (const directory of [compiler, source, path.join(source, "vendor"), path.join(library, "runtime")]) {
    await mkdir(directory, { recursive: true });
  }
  const runtime = "const token = {}; let count = 0; export const identity = () => token; export const visit = () => ++count;\n";
  await writeFile(path.join(library, "runtime", "uno_runtime.mjs"), runtime);
  await cp(path.join(library, "runtime"), path.join(compiler, "runtime"), { recursive: true });
  // An installed distribution may be read-only; copies are scratch space.
  assert.equal(spawnSync("chmod", ["-R", "u+w", path.join(compiler, "runtime")]).status, 0);
  await writeFile(path.join(source, "main.uno"), "export function main(): Int { return 42 }\n");
  await writeFile(path.join(source, "shim.mjs"), `
    import { identity, visit } from "../lib/runtime/uno_runtime.mjs";
    import { value, nestedIdentity } from "./vendor/value.mjs";
    export function answer(token) { return [value, token === identity(), token === nestedIdentity(), visit()]; }
  `);
  await writeFile(path.join(source, "vendor", "value.mjs"), `
    export { value, nestedIdentity } from "./nested.mjs";
  `);
  await writeFile(path.join(source, "vendor", "nested.mjs"), `
    import { identity } from "../../lib/runtime/uno_runtime.mjs";
    export const value = 42; export const nestedIdentity = identity;
  `);
  await writeFile(path.join(source, "vendor", "unreachable.mjs"), "this is intentionally invalid JavaScript");
  await mkdir(path.join(compiler, "modules", "entry"), { recursive: true });
  // These are static ESM fixtures for the compiler/packager contract, not compiler output claims.
  await writeFile(path.join(compiler, "modules", "entry", "module.mjs"), `
    import { identity, visit } from "../../runtime/uno_runtime.mjs";
    import { answer } from "./shim.mjs";
    export const result = [visit(), ...answer(identity())];
  `);
  await cp(path.join(source, "shim.mjs"), path.join(compiler, "modules", "entry", "shim.mjs"));
  const manifest = {
    format: "uno-web-v1",
    entry: "modules/entry/module.mjs",
    sourceRoot: source,
    libraryRoot: library,
    runtimeOutput: "runtime",
    modules: [{ source: path.join(source, "main.uno"), output: "modules/entry/module.mjs" }],
    externs: [{ source: path.join(source, "shim.mjs"), output: "modules/entry/shim.mjs" }],
  };
  const manifestPath = path.join(compiler, "uno-web.json");
  const configuration = { manifestPath, outputDir: path.join(root, "deploy"), entryOutput: "app.mjs", target: ["es2022"] };
  await writeFile(manifestPath, JSON.stringify(manifest));
  return { root, compiler, source, library, manifest, configuration };
}

test("esbuild follows transitive source ESM and shares one emitted runtime identity", async (t) => {
  const { configuration, source, library } = await fixture(t);
  const assembled = await assembleWeb(configuration);
  const app = await import(pathToFileURL(assembled.entry));
  assert.deepEqual(app.result, [1, 42, true, true, 2]);
  assert.ok(assembled.inputs.some((input) => input.endsWith("source/vendor/nested.mjs")));
  assert.ok(!assembled.inputs.some((input) => input.endsWith("unreachable.mjs")));
  assert.ok(!assembled.inputs.some((input) => path.resolve(configuration.manifestPath, "..", input) === path.join(library, "runtime", "uno_runtime.mjs")));
  await rm(source, { recursive: true });
  await rm(library, { recursive: true });
  const moved = `${assembled.entry}.moved.mjs`;
  await cp(assembled.entry, moved);
  assert.deepEqual((await import(pathToFileURL(moved))).result, [1, 42, true, true, 2]);
});

for (const change of ["mutated", "removed"]) {
  test(`assembly deploys captured extern bytes after the original shim is ${change}`, async (t) => {
    const data = await fixture(t);
    const source = path.join(data.source, "shim.mjs");
    if (change === "mutated") {
      await writeFile(source, "export const answer = () => ['live source was reread'];\n");
    } else {
      await rm(source);
    }
    const assembled = await assembleWeb(data.configuration);
    assert.deepEqual((await import(pathToFileURL(assembled.entry))).result, [1, 42, true, true, 2]);
    assert.ok(assembled.inputs.some((input) => input.endsWith("modules/entry/shim.mjs")));
    assert.ok(!assembled.inputs.some((input) => input.endsWith("source/shim.mjs")));
    assert.ok(assembled.inputs.some((input) => input.endsWith("source/vendor/nested.mjs")));
  });
}

test("emitted Uno modules do not require their original source files during assembly", async (t) => {
  const data = await fixture(t);
  await rm(path.join(data.source, "main.uno"));
  const assembled = await assembleWeb(data.configuration);
  assert.deepEqual((await import(pathToFileURL(assembled.entry))).result, [1, 42, true, true, 2]);
});

test("transitive imports select removed captured externs and a relocated captured runtime", async (t) => {
  const data = await fixture(t);
  const relocatedLibrary = path.join(data.root, "relocated-lib");
  await mkdir(relocatedLibrary);
  await cp(path.join(data.library, "runtime"), path.join(relocatedLibrary, "runtime"), { recursive: true });
  // An installed distribution may be read-only; copies are scratch space.
  assert.equal(spawnSync("chmod", ["-R", "u+w", path.join(relocatedLibrary, "runtime")]).status, 0);
  data.manifest.libraryRoot = relocatedLibrary;
  await writeFile(path.join(data.source, "shim.mjs"), `
    import { identity, visit } from "../relocated-lib/runtime/uno_runtime.mjs";
    import { value, nestedIdentity } from "./vendor/value.mjs";
    export function answer(token) { return [value, token === identity(), token === nestedIdentity(), visit()]; }
  `);
  await writeFile(path.join(data.source, "vendor/nested.mjs"), `
    import { identity } from "../../relocated-lib/runtime/uno_runtime.mjs";
    import { value } from "../captured.mjs";
    export { value }; export const nestedIdentity = identity;
  `);
  const captured = path.join(data.source, "captured.mjs");
  await writeFile(captured, "export const value = 42;\n");
  await cp(path.join(data.source, "shim.mjs"), path.join(data.compiler, "modules/entry/shim.mjs"));
  await cp(captured, path.join(data.compiler, "modules/entry/captured.mjs"));
  const sourceAlias = path.join(data.root, "source-alias");
  await symlink(data.source, sourceAlias);
  data.manifest.externs[0].source = path.join(sourceAlias, "shim.mjs");
  data.manifest.externs.push({ source: path.join(sourceAlias, "captured.mjs"), output: "modules/entry/captured.mjs" });
  await writeFile(data.configuration.manifestPath, JSON.stringify(data.manifest));
  await rm(path.join(data.source, "shim.mjs"));
  await rm(captured);
  await rm(path.join(relocatedLibrary, "runtime/uno_runtime.mjs"));
  const assembled = await assembleWeb(data.configuration);
  assert.deepEqual((await import(pathToFileURL(assembled.entry))).result, [1, 42, true, true, 2]);
  assert.equal(assembled.inputs.filter((input) => path.basename(input) === "uno_runtime.mjs").length, 1);
  assert.ok(assembled.inputs.some((input) => input.endsWith("modules/entry/captured.mjs")));
  assert.ok(!assembled.inputs.some((input) => input.includes("relocated-lib/runtime")));
});

test("multiple captured outputs of one extern share one module identity", async (t) => {
  const data = await fixture(t);
  const alternate = "modules/entry/alternate.mjs";
  await cp(path.join(data.compiler, "modules/entry/shim.mjs"), path.join(data.compiler, alternate));
  data.manifest.externs.push({ source: data.manifest.externs[0].source, output: alternate });
  await writeFile(data.configuration.manifestPath, JSON.stringify(data.manifest));
  await writeFile(path.join(data.compiler, "modules/entry/module.mjs"), `
    import { answer } from "./shim.mjs";
    import { answer as otherAnswer } from "./alternate.mjs";
    export const result = answer === otherAnswer;
  `);
  await rm(path.join(data.source, "shim.mjs"));
  const assembled = await assembleWeb(data.configuration);
  assert.equal((await import(pathToFileURL(assembled.entry))).result, true);
});

test("assembly rejects disagreeing captures of one extern source identity", async (t) => {
  const data = await fixture(t);
  const alternate = "modules/entry/alternate.mjs";
  await writeFile(path.join(data.compiler, alternate), "export const answer = () => 0;\n");
  data.manifest.externs.push({ source: data.manifest.externs[0].source, output: alternate });
  await writeFile(data.configuration.manifestPath, JSON.stringify(data.manifest));
  await assert.rejects(assembleWeb(data.configuration), /conflicting captured extern contents for source/);
});

test("a production Uno browser shim uses the emitted runtime and portable crypto dependency", async (t) => {
  const data = await fixture(t);
  const source = path.join(repository, "lib/std/web/crypto_shim.mjs");
  data.manifest.libraryRoot = path.join(repository, "lib");
  data.manifest.externs[0].source = source;
  await rm(path.join(data.compiler, "runtime"), { recursive: true });
  await cp(path.join(repository, "lib/runtime"), path.join(data.compiler, "runtime"), { recursive: true });
  await cp(source, path.join(data.compiler, "modules/entry/shim.mjs"));
  await writeFile(path.join(data.compiler, "modules/entry/module.mjs"), `
    import { isOk } from "../../runtime/uno_runtime.mjs";
    import { decodeBase64 } from "./shim.mjs";
    export const result = isOk(decodeBase64("QUJD"));
  `);
  await writeFile(data.configuration.manifestPath, JSON.stringify(data.manifest));
  const assembled = await assembleWeb(data.configuration);
  assert.equal((await import(pathToFileURL(assembled.entry))).result, true);
  assert.ok(assembled.inputs.some((input) => input.endsWith("runtime/std/uno/crypto_kernel.mjs")));
  assert.ok(!assembled.inputs.some((input) => path.resolve(data.compiler, input) === path.join(repository, "lib/runtime/uno_runtime.mjs")));
});

test("optional framework runtime imports select a relocated manifest library", async (t) => {
  const data = await fixture(t);
  const source = path.join(repository, "packages/web/browser/reactive_ui_shim.mjs");
  data.manifest.externs[0].source = source;
  await rm(path.join(data.library, "runtime"), { recursive: true });
  await cp(path.join(repository, "lib/runtime"), path.join(data.library, "runtime"), { recursive: true });
  await rm(path.join(data.compiler, "runtime"), { recursive: true });
  await cp(path.join(data.library, "runtime"), path.join(data.compiler, "runtime"), { recursive: true });
  await cp(source, path.join(data.compiler, "modules/entry/shim.mjs"));
  await writeFile(path.join(data.compiler, "modules/entry/module.mjs"), `
    import { list, isCtor } from "../../runtime/uno_runtime.mjs";
    import { textSignal } from "./shim.mjs";
    import { createStore, selectStore, replaceStore } from "${pathToFileURL(path.join(repository, "packages/web/browser/reactive_shim.mjs")).pathname}";
    const store = createStore({ label: "before" });
    const label = textSignal(selectStore(store, model => model.label), value => value);
    list([label]);
    let changes = 0;
    const detach = label.binding.attach(() => changes++);
    replaceStore(store, { label: "after" });
    await Promise.resolve();
    export const result = [isCtor(label, "BoundText"), label.binding.current, changes, Object.isFrozen(label.binding)];
    detach();
  `);
  await writeFile(data.configuration.manifestPath, JSON.stringify(data.manifest));
  const assembled = await assembleWeb(data.configuration);
  assert.deepEqual((await import(pathToFileURL(assembled.entry))).result, [true, "after", 1, false]);
  assert.equal(assembled.inputs.filter((input) => path.basename(input) === "uno_runtime.mjs").length, 1);
  assert.ok(!assembled.inputs.some((input) => path.resolve(data.compiler, input) === path.join(repository, "lib/runtime/uno_runtime.mjs")));
});

test("assembly rejects undeclared Uno runtime import subpaths", async (t) => {
  const data = await fixture(t);
  await writeFile(path.join(data.compiler, "modules/entry/shim.mjs"), 'import "#uno-runtime/unknown"; export const answer = () => 42;\n');
  await assert.rejects(assembleWeb(data.configuration), /unknown Uno runtime import: #uno-runtime\/unknown/);
});

for (const [label, change, expected] of [
  ["unsupported manifest version", (data) => { data.manifest.format = "uno-web-v2"; }, /unsupported web manifest format/],
  ["missing manifest field", (data) => { delete data.manifest.libraryRoot; }, /expected fields/],
  ["escaping output", (data) => { data.manifest.externs[0].output = "../escaped.mjs"; }, /contained relative artifact path/],
  ["colliding output", (data) => { data.manifest.externs[0].output = data.manifest.entry; }, /colliding artifact output/],
  ["runtime output collision", (data) => { data.manifest.externs[0].output = "runtime/uno_runtime.mjs"; }, /colliding artifact output/],
  ["missing captured extern", (data) => { data.manifest.externs[0].output = "modules/entry/missing.mjs"; }, /ENOENT/],
  ["missing entry", (data) => { data.manifest.entry = "absent.mjs"; }, /entry must identify/],
  ["duplicate source module", (data) => { data.manifest.modules.push({ ...data.manifest.modules[0], output: "modules/entry/shim.mjs" }); data.manifest.externs = []; }, /duplicate source module/],
  ["undeclared manifest field", (data) => { data.manifest.future = true; }, /expected fields/],
  ["output overlaps compiler artifacts", (data) => { data.configuration.outputDir = path.join(data.compiler, "deploy"); }, /must be separate/],
]) {
  test(`assembly rejects ${label}`, async (t) => {
    const data = await fixture(t);
    change(data);
    await writeFile(data.configuration.manifestPath, JSON.stringify(data.manifest));
    await assert.rejects(assembleWeb(data.configuration), expected);
  });
}

test("assembly rejects an emitted file symlink escaping the artifact directory", async (t) => {
  const data = await fixture(t);
  const emitted = path.join(data.compiler, "modules/entry/shim.mjs");
  await rm(emitted);
  await symlink(path.join(data.source, "shim.mjs"), emitted);
  await assert.rejects(assembleWeb(data.configuration), /escapes.*through a symlink/);
});

test("missing transitive dependencies fail through the real esbuild resolver", async (t) => {
  const data = await fixture(t);
  await rm(path.join(data.source, "shim.mjs"));
  await rm(path.join(data.source, "vendor/nested.mjs"));
  await assert.rejects(assembleWeb(data.configuration), /Could not resolve.*nested\.mjs/);
});

test("nonliteral dynamic imports cannot remain outside the deployable module graph", async (t) => {
  const data = await fixture(t);
  await writeFile(path.join(data.compiler, "modules/entry/shim.mjs"), "export const answer = (name) => import(name);\n");
  await assert.rejects(assembleWeb(data.configuration), /dynamic import|not be bundled/i);
});

test("literal dynamic imports join the deployable module graph", async (t) => {
  const data = await fixture(t);
  await writeFile(path.join(data.compiler, "modules/entry/shim.mjs"), "export const answer = () => import('./vendor/nested.mjs');\n");
  await writeFile(path.join(data.compiler, "modules/entry/module.mjs"), "import { answer } from './shim.mjs'; export const result = (await answer()).value;\n");
  const assembled = await assembleWeb(data.configuration);
  assert.equal((await import(pathToFileURL(assembled.entry))).result, 42);
});

test("nonliteral require calls cannot remain outside the deployable module graph", async (t) => {
  const data = await fixture(t);
  await writeFile(path.join(data.compiler, "modules/entry/shim.mjs"), "export const answer = (name) => require(name);\n");
  await assert.rejects(assembleWeb(data.configuration), /require.*not be bundled/i);
});

test("deployment rejects a directory symlink into compiler artifacts", async (t) => {
  const data = await fixture(t);
  await symlink(data.compiler, data.configuration.outputDir);
  await assert.rejects(assembleWeb(data.configuration), /outputDir resolves.*through a symlink/);
});

test("deployment rejects file symlinks", async (t) => {
  const data = await fixture(t);
  await mkdir(data.configuration.outputDir);
  await symlink(path.join(data.source, "shim.mjs"), path.join(data.configuration.outputDir, "app.mjs"));
  await assert.rejects(assembleWeb(data.configuration), /ELOOP/);
});

test("deployment rebuilds regular output files", async (t) => {
  const data = await fixture(t);
  await assembleWeb(data.configuration);
  await writeFile(path.join(data.source, "vendor/nested.mjs"), "export const value = 43; export const nestedIdentity = () => null;\n");
  const assembled = await assembleWeb(data.configuration);
  assert.deepEqual((await import(pathToFileURL(assembled.entry))).result, [1, 43, true, false, 2]);
});
