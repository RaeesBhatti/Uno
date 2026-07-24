import { Ok, Err } from "../ono_runtime.mjs";
import { OutOfRange } from "./core.mjs";

export function fromInt(of) {
  if (!Number.isInteger(of) || of < 0 || !Number.isSafeInteger(of)) {
    return Err(OutOfRange);
  }
  return Ok(of);
}

export function from(of) {
  return fromInt(of);
}

export function toInt(of) {
  return of;
}

export function toString(of) {
  return String(of);
}
