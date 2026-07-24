
function freeze(x) { return Object.freeze(x); }
function Some(value) { return freeze({ tag: "Some", value }); }
const None = freeze({ tag: "None" });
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
export function insert(of, item) {
  for (let i = 0; i < of.length; i++) if (eq(of[i], item)) return of;
  return freeze([...of, item]);
}
export function find(of, item) {
  for (let i = 0; i < of.length; i++) if (eq(of[i], item)) return Some(of[i]);
  return None;
}
