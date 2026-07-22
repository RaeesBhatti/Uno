import { Some, None } from "../ono_runtime.mjs";

const MIN = 0;
const MAX = 4294967295;

export function fromInt(of) {
  if (!Number.isInteger(of) || of < MIN || of > MAX) return None;
  return Some(of);
}

export function toInt(of) {
  return of;
}

export function toString(of) {
  return String(of);
}
