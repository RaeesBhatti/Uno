import { Some, None } from "../ono_runtime.mjs";

export function fromInt(of) {
  if (!Number.isInteger(of) || of < 0 || !Number.isSafeInteger(of)) {
    return None;
  }
  return Some(of);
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
