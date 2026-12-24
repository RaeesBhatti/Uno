// The web uno:text/builder shim must encode each appended source once, even when
// uno:html interleaves slices of one large source with small escape chunks
// (`&amp;`, `\/`). Re-encoding the large source per slice made web HTML
// rendering quadratic. Encoding work is observed at the platform TextEncoder.
import assert from "node:assert/strict";
import { test } from "node:test";

let encodedUnits = 0;
const encode = TextEncoder.prototype.encode;
TextEncoder.prototype.encode = function countedEncode(input) {
  encodedUnits += String(input).length;
  return encode.call(this, input);
};
const builder = await import("../lib/std/uno/text/builder_shim.mjs");
const { ctorName } = await import("../lib/runtime/uno_runtime.mjs");

function appendedBuilder(result) {
  assert.equal(ctorName(result), "Appended");
  return result.builder;
}

test("interleaved slices of one large source encode it once", () => {
  const run = "🙂<&\"'abcdefghij";
  const source = run.repeat(20_000);
  const runBytes = new TextEncoder().encode(run).byteLength;
  const slices = 20_000;
  encodedUnits = 0;
  let target = builder.create(Number.MAX_SAFE_INTEGER - 1, 64);
  for (let index = 0; index < slices; index++) {
    target = appendedBuilder(builder.appendSlice(target, source, index * runBytes, (index + 1) * runBytes));
    target = appendedBuilder(builder.appendSlice(target, "&amp;", 0, 5));
  }
  const output = builder.finish(target);
  assert.equal(output.value, (run + "&amp;").repeat(slices));
  // One encode of the large source plus the small chunks; quadratic re-encoding
  // would count about `slices * source.length` (~6.4e9) code units.
  assert.ok(encodedUnits <= source.length + slices * 16, `encoded ${encodedUnits} code units for a ${source.length}-unit source`);
});

test("a slice outside its source is clamped to it", () => {
  const target = appendedBuilder(builder.appendSlice(builder.create(1024, 16), "abc", 1, 4));
  const complete = appendedBuilder(builder.appendSlice(target, "abc", -1, 1));
  assert.equal(builder.finish(complete).value, "bca");
});
