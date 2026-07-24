// Host primitives for ono:list (structural List = frozen array).
function freezeList(arr) {
  return Object.freeze(arr);
}

function Some(value) {
  return Object.freeze({ tag: "Some", value });
}
const None = Object.freeze({ tag: "None" });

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
    const keys = Object.keys(a).filter((k) => k !== "tag");
    for (const k of keys) if (!eq(a[k], b[k])) return false;
    return true;
  }
  return false;
}

export function length(of) {
  return of.length;
}

export function prepend(item, onto) {
  return freezeList([item, ...onto]);
}

export function append(item, onto) {
  return freezeList([...onto, item]);
}

export function sort(of, by) {
  const copy = of.slice();
  copy.sort((a, b) => by(a, b));
  return freezeList(copy);
}

export function find(of, item) {
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i], item)) return Some(of[i]);
  }
  return None;
}
