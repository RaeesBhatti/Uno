import { freeze, Some, None, eq } from "../ono_runtime.mjs";

// Set representation: frozen array of unique elements (structural eq).

export function empty() {
  return freeze([]);
}

export function find(of, item) {
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i], item)) return Some(of[i]);
  }
  return None;
}

export function insert(of, item) {
  if (find(of, item).tag === "Some") return of;
  return freeze([...of, item]);
}
