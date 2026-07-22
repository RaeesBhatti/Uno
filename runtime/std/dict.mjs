import { freeze, Some, None, eq } from "../ono_runtime.mjs";

// Dict representation: frozen array of [key, value] pairs (order of insertion).
// Structural keys via eq. Stack-safe iteration.

function pairsOf(dict) {
  return dict;
}

export function empty() {
  return freeze([]);
}

export function get(of, key) {
  const pairs = pairsOf(of);
  for (let i = 0; i < pairs.length; i++) {
    if (eq(pairs[i][0], key)) return Some(pairs[i][1]);
  }
  return None;
}

export function insert(of, key, value) {
  const pairs = pairsOf(of);
  const out = [];
  let replaced = false;
  for (let i = 0; i < pairs.length; i++) {
    if (eq(pairs[i][0], key)) {
      out.push(freeze([key, value]));
      replaced = true;
    } else {
      out.push(pairs[i]);
    }
  }
  if (!replaced) out.push(freeze([key, value]));
  return freeze(out);
}
