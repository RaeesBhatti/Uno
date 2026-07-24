import { Ok, Err } from "../runtime/ono_runtime.mjs";
import { OutOfRange } from "./core.mjs";

export function fromInt(of) {
  if (!Number.isInteger(of) || of < 0 || of > 4294967295) {
    return Err(OutOfRange);
  }
  return Ok(of);
}

export function toInt(of) {
  return of;
}

export function toString(of) {
  return String(of);
}
