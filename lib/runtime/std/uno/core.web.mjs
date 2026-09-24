import { nullaryCtor, shapeCtor } from "../../uno_runtime.mjs";

export const OutOfRange = nullaryCtor("OutOfRange");

export const Less = nullaryCtor("Less");
export const Equal = nullaryCtor("Equal");
export const Greater = nullaryCtor("Greater");

export const Keep = nullaryCtor("Keep");
export const Drop = nullaryCtor("Drop");

// Overflow / DivisionByZero are language ambient (R-ARITH-RESULT) and come
// from uno_runtime; core.uno re-exports them when built from source.

export function DecodeError(path, message) {
  return shapeCtor("DecodeError", { path, message });
}

export function EncodeError(path, message) {
  return shapeCtor("EncodeError", { path, message });
}

export function makeDecodeError(path, message) {
  return DecodeError(path, message);
}
