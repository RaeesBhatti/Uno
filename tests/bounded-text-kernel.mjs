import {
  builderAppendByte,
  builderAppendSlice,
  builderCreate,
  builderFinish,
} from "../lib/std/ono/bounded_text_shim.mjs";
import { isErr, isOk } from "../lib/runtime/ono_runtime.mjs";

const zero = builderAppendSlice(builderCreate(0), "", 0, 0);
if (!isOk(zero) || builderFinish(zero.value) !== "") process.exitCode = 1;

const exact = builderAppendSlice(builderCreate(3), "abc", 0, 3);
if (!isOk(exact) || builderFinish(exact.value) !== "abc") process.exitCode = 1;

const exceeded = builderAppendSlice(builderCreate(3), "abcd", 0, 4);
if (!isErr(exceeded)) process.exitCode = 1;

const byteExceeded = builderAppendByte(builderCreate(0), 65);
if (!isErr(byteExceeded)) process.exitCode = 1;

const unicode = builderAppendSlice(builderCreate(2), "éx", 0, 2);
if (!isOk(unicode) || builderFinish(unicode.value) !== "é") process.exitCode = 1;

function mustThrow(operation) {
  try {
    operation();
    process.exitCode = 1;
  } catch {
    // Expected invariant violation.
  }
}

mustThrow(() => builderAppendByte(builderCreate(1), 256));
mustThrow(() => builderAppendSlice(builderCreate(1), "a", 0, 2));

const consumed = builderCreate(0);
if (!isErr(builderAppendByte(consumed, 65))) process.exitCode = 1;
mustThrow(() => builderFinish(consumed));
