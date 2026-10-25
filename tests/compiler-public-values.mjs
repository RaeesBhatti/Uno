// Reject incomplete public interfaces and mismatched imports through the CLI.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { access, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 4, "usage: node tests/compiler-public-values.mjs <compiler> <library>");
const compiler = resolve(process.argv[2]), library = resolve(process.argv[3]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-public-values-"));
const environment = { ...process.env, UNO_LIB: library,
  UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

function run({ args, status }) {
  const result = spawnSync(compiler, args, { cwd: repository, env: environment,
    encoding: "utf8", timeout: 120_000, maxBuffer: 4 * 1024 * 1024 });
  assert.ifError(result.error);
  assert.equal(result.signal, null, result.stderr);
  assert.equal(result.status, status, result.stdout + result.stderr);
  return result;
}

try {
  for (const [fixture, code] of [
    ["exported_value_missing_type", "E0311"],
    ["exported_aggregate_missing_type", "E0311"],
    ["exported_value_incomplete_type", "E0011"],
    ["imported_unannotated_value_mismatch", "E0311"],
    ["imported_annotated_value_mismatch", "E0841"],
    ["exported_constructor_payload_incomplete_type", "E0011"],
    ["exported_constructor_field_incomplete_type", "E0011"],
    ["exported_constructor_private_field_incomplete_type", "E0011"],
    ["extern_return_incomplete_type", "E0011"],
    ["extern_parameter_incomplete_type", "E0011"],
    ["extern_missing_return_type", "E0011"],
    ["extern_missing_parameter_type", "E0011"],
    ["private_constructor_incomplete_type", "E0011"],
    ["private_function_missing_parameter", "E0311"],
    ["private_module_value_incomplete_type", "E0011"],
    ["local_value_incomplete_type", "E0011"],
    ["local_builtin_annotation_incomplete", "E0311"],
    ["private_constructor_incomplete_arguments", "E0311"],
    ["private_module_annotation_incomplete_arguments", "E0311"],
    ["uncontextual_lambda_missing_parameter", "E0311"],
    ["private_inferred_return_incomplete_type", "E0311"],
    ["private_forward_return_inference", "E0311"],
    ["private_recursive_return_inference", "E0311"],
    ["contextual_lambda_return_type", "E0401"],
  ]) {
    const source = `src/corpus/check/fail/${fixture}.uno`;
    assert.match(run({ args: ["check", source], status: 1 }).stderr, new RegExp(code));
    const output = join(scratch, fixture);
    const rejected = run({ args: ["build", source, "--target", "web", "--out", output], status: 1 });
    assert.match(rejected.stderr, new RegExp(code));
    await assert.rejects(access(output), { code: "ENOENT" });
    console.log(`PASS ${fixture}: ${code}, no emitted artifacts`);
  }
  for (const fixture of ["private_value_inference", "imported_annotated_value_member",
    "exported_constructor_complete_type", "extern_complete_signature",
    "private_complete_return_inference", "contextual_lambda_annotation", "nullary_lambda_type_annotation", "fold_option_callback",
    "private_forward_return_annotation", "private_recursive_return_annotation", "private_prior_return_inference"]) {
    run({ args: ["check", `src/corpus/check/pass/${fixture}.uno`], status: 0 });
  }
  console.log("PASS public value signatures reject holes; local inference remains valid");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
