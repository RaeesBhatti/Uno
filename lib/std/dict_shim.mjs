import { Some, None, freeze } from "../runtime/ono_runtime.mjs";

function eq(a, b) {
  if (Object.is(a, b)) return true;
  if (a == null || b == null) return false;
  if (typeof a !== typeof b) return false;
  if (typeof a !== "object") return false;
  if (Array.isArray(a) && Array.isArray(b)) {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) if (!eq(a[i], b[i])) return false;
    return true;
  }
  if (a.tag !== undefined && b.tag !== undefined) {
    if (a.tag !== b.tag) return false;
    for (const k of Object.keys(a)) if (k !== "tag" && !eq(a[k], b[k])) return false;
    return true;
  }
  return false;
}
export function empty() { return freeze([]); }
export function get(of, key) {
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i][0], key)) return Some(of[i][1]);
  }
  return None;
}
export function insert(of, key, value) {
  const out = [];
  let found = false;
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i][0], key)) {
      out.push(freeze([key, value]));
      found = true;
    } else out.push(of[i]);
  }
  if (!found) out.push(freeze([key, value]));
  return freeze(out);
}
