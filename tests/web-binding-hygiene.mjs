import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const [compilerArgument, libraryArgument] = process.argv.slice(2);
assert.ok(compilerArgument && libraryArgument, "usage: node tests/web-binding-hygiene.mjs <compiler> <library-root>");
const compiler = resolve(compilerArgument);
const library = resolve(libraryArgument);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-web-binding-hygiene-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function run({ command, args }) {
  const result = spawnSync(command, args, {
    cwd: repository, env: environment, encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `${command} ${args.join(" ")}\n${result.stdout}\n${result.stderr}`);
}

try {
  for (const name of ["main", "invoice", "protocol_alias", "protocol_plain", "protocol_duplicate", "template_cooked", "public_surface", "nullary_calls"]) {
    for (const target of ["posix", "web"]) {
      const output = join(scratch, `${name}-${target}`);
      run({ command: compiler, args: ["build", `tests/build_programs/web_binding_hygiene/${name}.uno`, "--target", target, "--out", output] });
      if (target === "posix") run({ command: join(output, name), args: [] });
      else {
        run({ command: process.execPath, args: ["tests/web-esm-runner.mjs", join(output, `${name}.mjs`)] });
        if (name === "public_surface") {
          const exports = await import(pathToFileURL(join(output, `${name}.mjs`)));
          assert.deepEqual(Object.keys(exports).sort(), ["Public", "hidden", "main"]);
        }
      }
    }
  }
  const source = join(repository, "tests/build_programs/web_binding_hygiene/public_surface.uno");
  for (const constructor of ["Internal", "Hidden"]) {
    const probe = join(scratch, `reject-${constructor}.uno`);
    await writeFile(probe, `import "file:${source}" as module\nexport function main(): Int { let make = module.${constructor} let value = make(value: 42) value return 0 }\n`);
    const rejected = spawnSync(compiler, ["check", probe], { cwd: repository, env: environment, encoding: "utf8", timeout: 120_000 });
    assert.ifError(rejected.error);
    assert.equal(rejected.status, 1, `namespace import exposed ${constructor}: ${rejected.stdout}\n${rejected.stderr}`);
    assert.match(rejected.stdout + rejected.stderr, /E0[0-9]+/);
  }
  console.log("web binding hygiene: native/web scope, named calls, exports, special fields, recursion and dashboard invoice form passed");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
