// Runtime fallback for uno:record (when package is not on the emit graph).

import { None, Some } from "../../uno_runtime.mjs";

function keyString(key) {
  if (typeof key === "string") return key;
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
