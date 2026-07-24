import { Ok, Err } from "../runtime/ono_runtime.mjs";

function NaN_() {
  return Object.freeze({ tag: "NaN" });
}
function PosInfinity() {
  return Object.freeze({ tag: "PosInfinity" });
}
function NegInfinity() {
  return Object.freeze({ tag: "NegInfinity" });
}

export function toString(of) {
  return String(of);
}

/** Host boundary: only finite numbers are Ono `Float`. */
export function fromHost(of) {
  if (typeof of !== "number") {
    return Err(NaN_());
  }
  if (Number.isNaN(of)) {
    return Err(NaN_());
  }
  if (of === Number.POSITIVE_INFINITY) {
    return Err(PosInfinity());
  }
  if (of === Number.NEGATIVE_INFINITY) {
    return Err(NegInfinity());
  }
  return Ok(of);
}
