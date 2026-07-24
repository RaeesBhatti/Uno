import { Ok, Err } from "../runtime/ono_runtime.mjs";
import { OutOfRange } from "./core.mjs";

export function fromInt(of) {
  if (!Number.isInteger(of) || of < -2147483648 || of > 2147483647) {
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
