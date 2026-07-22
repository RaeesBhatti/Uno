import { freeze, eq } from "../ono_runtime.mjs";

// Set representation: frozen array of unique elements (structural eq).

export function empty() {
  return freeze([]);
}

export function contains(of, item) {
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i], item)) return true;
  }
  return false;
}

export function insert(of, item) {
  if (contains(of, item)) return of;
  return freeze([...of, item]);
}
