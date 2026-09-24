import { freeze, Some, None, eq, isSome } from "../../uno_runtime.mjs";

// Set representation: frozen array of unique elements (structural eq).

export function from(items) {
  let out = [];
  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    let found = false;
    for (let j = 0; j < out.length; j++) {
      if (eq(out[j], item)) {
        found = true;
        break;
      }
    }
    if (!found) out.push(item);
  }
  return freeze(out);
}

export function find(of, item) {
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i], item)) return Some(of[i]);
  }
  return None;
}

export function insert(of, item) {
  if (isSome(find(of, item))) return of;
  return freeze([...of, item]);
}

export function toList(of) {
  return of;
}
