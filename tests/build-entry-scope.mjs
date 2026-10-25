// One build invocation is one entry graph and one output artifact. Two entries
// sharing an output directory used to exit 0 while the second project's module
// overwrote the first's. Real production CLI plus real node execution.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, mkdir, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/build-entry-scope.mjs <uno> <library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const scratch = await mkdtemp(join(tmpdir(), "uno-build-entry-scope-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function run(args) {
  const result = spawnSync(compiler, args, { cwd: scratch, env: environment, encoding: "utf8", timeout: 180_000, maxBuffer: 8 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `terminated by ${result.signal}: ${args.join(" ")}`);
  return result;
}

async function project({ directory, entry, value }) {
  await mkdir(join(scratch, directory), { recursive: true });
  await writeFile(join(scratch, directory, "lib.uno"), `export function value(): Int { return ${value} }\n`);
  await writeFile(join(scratch, directory, `${entry}.uno`), `import "file:./lib.uno" as lib\nexport function main(): Int { return lib.value() }\n`);
}

try {
  await project({ directory: "x", entry: "a", value: 1 });
  await project({ directory: "y", entry: "b", value: 2 });
  await project({ directory: "z", entry: "a", value: 3 });

  // Multiple entries are rejected before any write, whatever the output directory.
  for (const [entries, output] of [[["x/a.uno", "y/b.uno"], "shared"], [["x/a.uno", "z/a.uno"], "same"]]) {
    const result = run(["build", ...entries, "--target", "web", "--out", output]);
    assert.equal(result.status, 2, `${entries}: expected exit 2\n${result.stdout}\n${result.stderr}`);
    assert.match(result.stderr, /build takes exactly one source/);
    assert.ok(!(await readdir(scratch)).includes(output), `${output} must not be created`);
  }

  // Each entry builds into its own output and keeps its own code.
  for (const [entry, output, expected] of [["x/a.uno", "out-x", 1], ["y/b.uno", "out-y", 2], ["z/a.uno", "out-z", 3]]) {
    const built = run(["build", entry, "--target", "web", "--out", output]);
    assert.equal(built.status, 0, `${entry}\n${built.stdout}\n${built.stderr}`);
    const name = entry.split("/")[1].replace(".uno", ".mjs");
    const module = await import(pathToFileURL(join(scratch, output, name)).href);
    assert.equal(module.main(), expected, `${entry} must call its own project's lib`);
  }
  console.log("PASS build entry scope: multiple entries rejected before writes; separate outputs keep their own code");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
