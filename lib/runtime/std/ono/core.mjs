import { nullaryCtor, freeze } from "../../ono_runtime.mjs";

export const OutOfRange = nullaryCtor("OutOfRange");

export const Less = nullaryCtor("Less");
export const Equal = nullaryCtor("Equal");
export const Greater = nullaryCtor("Greater");

export const Keep = nullaryCtor("Keep");
export const Drop = nullaryCtor("Drop");

// Overflow / DivisionByZero are language ambient (R-ARITH-RESULT) and come
// from ono_runtime; core.ono re-exports them when built from source.

export function DecodeError(path, message) {
  // Match single-ctor shape emit (tag optional for match).
  return freeze({ path, message });
}
