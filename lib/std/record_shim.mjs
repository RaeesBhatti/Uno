// Host shim for ono:record — dynamic own-property access on frozen records.
// Keys may be String or integer-family numbers; numbers are stringified.

import { None, Some } from "./option.mjs";

function keyString(key) {
  if (typeof key === "string") return key;
  // Int / UInt / fixed-width carriers are plain JS numbers at runtime.
  return String(key);
}

export function has(of, key) {
  return Object.prototype.hasOwnProperty.call(of, keyString(key));
}

export function get(of, key) {
  const k = keyString(key);
  if (!Object.prototype.hasOwnProperty.call(of, k)) {
    return None;
  }
  return Some(of[k]);
}
