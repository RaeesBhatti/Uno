// Build through the real compiler and execute emitted ESM. Pass a runnable
// compiler built from the working source; this runner never replaces bin/uno.
import assert from "node:assert/strict";
import { assembleWeb } from "../packages/dev/web.mjs";
import { spawnSync } from "node:child_process";
import { cp, mkdtemp, readFile, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const compilerArgument = process.argv[2];
assert.ok(compilerArgument, "usage: node tests/web-module-identity.mjs <compiler>");
const compiler = resolve(compilerArgument);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const fixture = join(repository, "tests/build_programs/web_module_identity");
const scratch = await mkdtemp(join(tmpdir(), "uno-web-module-identity-"));

async function filesIn(directory) {
  const entries = await readdir(directory, { withFileTypes: true });
  const groups = await Promise.all(entries.map(async (entry) => {
    const path = join(directory, entry.name);
    return entry.isDirectory() ? filesIn(path) : [path];
  }));
  return groups.flat();
}

async function buildAndRun({ source, output }) {
  const result = spawnSync(compiler, ["build", join(source, "main.uno"), "--target", "web", "--out", output], {
    cwd: repository,
    env: process.env,
    encoding: "utf8",
    timeout: 120_000,
    maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `web build failed:\n${result.stdout}\n${result.stderr}`);

  const entry = join(output, "main.mjs");
  const entrySource = await readFile(entry, "utf8");
  const specifiers = [...entrySource.matchAll(/^import(?: .*? from)? "([^"]+)";/gm)]
    .map((match) => match[1])
    .filter((specifier) => specifier.includes("/modules/"));
  assert.equal(specifiers.length, 4, "entry must retain all four user imports");
  const moduleUrls = specifiers.map((specifier) => new URL(specifier, pathToFileURL(entry)));
  assert.equal(new Set(moduleUrls.map((url) => url.href)).size, 4, "distinct sources must have distinct import URLs");
  assert.equal(new Set(moduleUrls.map((url) => url.href.toLowerCase())).size, 4, "artifact URLs must survive case-insensitive filesystems");

  const importedSources = await Promise.all(moduleUrls.map((url) => readFile(url, "utf8")));
  for (const filename of ["left/item.uno", "right/item.uno", "left/Case.uno", "right/case.uno"]) {
    assert.ok(importedSources.some((content) => content.includes(`// source: ${join(source, filename)}\n`)), `missing generated module for ${filename}`);
  }
  const upperIndex = importedSources.findIndex((content) => content.includes(`// source: ${join(source, "left/Case.uno")}\n`));
  const lowerIndex = importedSources.findIndex((content) => content.includes(`// source: ${join(source, "right/case.uno")}\n`));
  const upperComponent = moduleUrls[upperIndex].pathname.split("/").at(-2);
  const lowerComponent = moduleUrls[lowerIndex].pathname.split("/").at(-2);
  assert.notEqual(upperComponent.toLowerCase(), lowerComponent.toLowerCase(), "case-only source filenames must remain distinct after artifact case folding");
  const generated = await filesIn(join(output, "modules"));
  assert.equal(generated.filter((path) => path.endsWith("/module.mjs")).length, 4);
  for (const url of moduleUrls.filter((_, index) => importedSources[index].includes('"./vendor/value.mjs"'))) {
    const declaredShim = await readFile(new URL("./vendor/value.mjs", url), "utf8");
    assert.match(declaredShim, /nested/, "compiler preserves each declared extern source");
  }
  const deployment = await assembleWeb({
    manifestPath: join(output, "uno-web.json"),
    outputDir: output + "-deploy",
    entryOutput: "main.mjs",
    target: ["es2022"],
  });
  assert.ok(deployment.inputs.some((path) => path.endsWith("left/vendor/nested.mjs")), "packager must include the left transitive dependency");
  assert.ok(deployment.inputs.some((path) => path.endsWith("right/vendor/nested.mjs")), "packager must include the right transitive dependency");
  const module = await import(pathToFileURL(deployment.entry).href);
  assert.equal(await module.main(), 0, "same-basename modules and local externs must keep their own values");
  return generated.map((path) => relative(output, path)).sort();
}

try {
  const originalLayout = await buildAndRun({ source: fixture, output: join(scratch, "original") });
  const relocated = join(scratch, "relocated");
  await cp(fixture, relocated, { recursive: true });
  const relocatedLayout = await buildAndRun({ source: relocated, output: join(scratch, "relocated-output") });
  assert.deepEqual(relocatedLayout, originalLayout, "moving a source tree must preserve its emitted artifact layout");
  process.stdout.write("web module identity and extern relocation: ok\n");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
