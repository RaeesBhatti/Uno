// Run through the production compiler CLI, including imported library metadata.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/check-lexical-shadow.mjs <uno> <library-root>");
const compiler = resolve(process.argv[2]);
const libraryRoot = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const corpus = join(repository, "src/corpus/check");
const cases = [
  { file: "pass/lexical_shadow_block_inference.uno", diagnostic: null },
  { file: "pass/lexical_shadow_text_split.uno", diagnostic: null },
  { file: "fail/lexical_shadow_generic_argument.uno", diagnostic: /error\[E0401\].*List<String>.*List<Int>/ },
  { file: "fail/lexical_shadow_produce_type.uno", diagnostic: /error\[E0412\].*expected `String`, found `Int`/ },
];

for (const { file, diagnostic } of cases) {
  const result = spawnSync(compiler, ["check", join(corpus, file)], {
    cwd: repository,
    encoding: "utf8",
    timeout: 30_000,
    maxBuffer: 4 * 1024 * 1024,
    env: {
      ...process.env,
      UNO_LIB: libraryRoot,
      UNO_MAX_HEAP_BYTES: "402653184",
      UNO_STACK_SIZE: "67108864",
    },
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `${file}: compiler exited from ${result.signal}`);
  const output = result.stdout + result.stderr;
  assert.equal(result.status, diagnostic === null ? 0 : 1, `${file}:\n${output}`);
  if (diagnostic !== null) assert.match(output, diagnostic, file);
  process.stdout.write(`${file}: ok\n`);
}
