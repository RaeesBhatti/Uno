// Binder/module-alias shadowing (§4.1, E0422) and labeled calls of function
// values (R-CALL-LABELS) through the production `uno check`.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/binder-and-call-label-rules.mjs <uno> <library-root>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const corpus = join(resolve(dirname(fileURLToPath(import.meta.url)), ".."), "src/corpus/check");
const cases = [
  ["fail/module_alias_shadow_parameter.uno", /error\[E0422\]: binding `bytes` shadows the imported module `uno:bytes`/],
  ["fail/module_alias_shadow_let.uno", /error\[E0422\]: binding `list` shadows/],
  ["fail/module_alias_shadow_let_pattern.uno", /error\[E0422\]: binding `string` shadows/],
  ["fail/module_alias_shadow_match_pattern.uno", /error\[E0422\]: binding `string` shadows/],
  ["fail/module_alias_shadow_lambda.uno", /error\[E0422\]: binding `string` shadows/],
  ["fail/call_label_function_parameter.uno", /error\[E0711\]: function value of type .* has no parameter labels/],
  ["fail/call_label_function_parameter_wrong.uno", /error\[E0713\]: unknown label `other`/],
  ["fail/call_label_lambda_unlabeled.uno", /error\[E0711\]/],
  ["pass/call_label_function_value.uno", null],
];
for (const [file, diagnostic] of cases) {
  const result = spawnSync(compiler, ["check", join(corpus, file)], {
    encoding: "utf8", timeout: 60_000,
    env: { ...process.env, UNO_LIB: library, UNO_MAX_HEAP_BYTES: "402653184", UNO_STACK_SIZE: "67108864" },
  });
  assert.ifError(result.error);
  const output = result.stdout + result.stderr;
  assert.equal(result.status, diagnostic === null ? 0 : 1, `${file}\n${output}`);
  if (diagnostic !== null) assert.match(output, diagnostic, file);
  console.log(`PASS ${file}`);
}
