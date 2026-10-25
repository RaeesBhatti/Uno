// Compile production runtime definitions without reconstructing or mocking them.
// This exercises the LLVM ABI; compiler lowering belongs in the Uno fixtures.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";

function literals(block) {
  return [...block.matchAll(/^\s*(?:return|\+)\s*("(?:[^"\\]|\\.)*")/gm)]
    .map((match) => JSON.parse(match[1])).join("");
}

function run({ program, arguments: args }) {
  const result = spawnSync(program, args, { encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `${program} failed:\n${result.stdout}\n${result.stderr}`);
}

export async function buildRuntimeProbe({ llvmDirectory, emitterPath, outputDirectory, entrypoints, extraIr, driverSource }) {
  const source = await readFile(emitterPath, "utf8");
  const headerStart = source.indexOf('    + "%UnoVal = type');
  const headerEnd = source.indexOf('    + decls +', headerStart);
  assert.ok(headerStart >= 0 && headerEnd > headerStart, "production LLVM header not found");
  let runtime = literals(source.slice(headerStart, headerEnd));
  for (const name of ["runtimeCoreDefinitions", "runtimeOwnedStorageDefinitions", "runtimeArcDefinitions", "runtimePublicArcDefinitions"]) {
    const start = source.indexOf(`function ${name}(`);
    const end = source.indexOf("\nfunction ", start + 1);
    assert.ok(start >= 0 && end > start, `production ${name} not found`);
    runtime += literals(source.slice(start, end));
  }
  const definitions = new Map([...runtime.matchAll(/^define [^\n]*\n.*?^}\n/gms)]
    .map((match) => [match[0].match(/@([^ (]+)/)[1], match[0]]));
  const needed = new Set(entrypoints);
  for (const name of needed) {
    const definition = definitions.get(name);
    assert.ok(definition, `production ${name} not found`);
    for (const reference of definition.matchAll(/@([^\s(,\[\]]+)/g)) {
      if (definitions.has(reference[1])) needed.add(reference[1]);
    }
  }
  runtime = runtime.replace(/^define [^\n]*\n.*?^}\n/gms, "")
    + [...needed].map((name) => definitions.get(name)).join("") + extraIr;
  const ir = join(outputDirectory, "runtime.ll");
  const driver = join(outputDirectory, "driver.c");
  const executable = join(outputDirectory, "runtime-probe");
  await writeFile(ir, runtime);
  await writeFile(driver, driverSource);
  run({ program: join(llvmDirectory, "opt"), arguments: ["-passes=verify", "-disable-output", ir] });
  run({ program: join(llvmDirectory, "clang"), arguments: ["-O2", ir, driver, "-o", executable] });
  return executable;
}
