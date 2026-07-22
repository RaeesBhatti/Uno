import { freeze, Some, None, eq } from "../ono_runtime.mjs";

function freezeList(arr) {
  return freeze(arr);
}

export function map(of, transform) {
  const out = new Array(of.length);
  for (let i = 0; i < of.length; i++) {
    out[i] = transform(of[i]);
  }
  return freezeList(out);
}

export function filter(of, where) {
  const out = [];
  for (let i = 0; i < of.length; i++) {
    if (where(of[i])) out.push(of[i]);
  }
  return freezeList(out);
}

export function fold(over, from, withFn) {
  let acc = from;
  for (let i = 0; i < over.length; i++) {
    acc = withFn(acc, over[i]);
  }
  return acc;
}

export function length(of) {
  return of.length;
}

export function isEmpty(of) {
  return of.length === 0;
}

export function sort(of, by) {
  const copy = of.slice();
  copy.sort((a, b) => by(a, b));
  return freezeList(copy);
}

export function head(of) {
  if (of.length === 0) return None;
  return Some(of[0]);
}

export function prepend(item, onto) {
  return freezeList([item, ...onto]);
}

export function append(item, onto) {
  return freezeList([...onto, item]);
}

export function contains(of, item, comparedWith) {
  for (let i = 0; i < of.length; i++) {
    if (comparedWith(of[i], item)) return true;
  }
  return false;
}

// Stack-safe structural equality helper for list elements when needed.
export function containsEq(of, item) {
  return contains(of, item, eq);
}
