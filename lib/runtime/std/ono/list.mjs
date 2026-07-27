import { freeze, Some, None, eq } from "../../ono_runtime.mjs";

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

// R-NO-PROP: where returns Option<T> — Some keeps the value, None drops.
export function filter(of, where) {
  const out = [];
  for (let i = 0; i < of.length; i++) {
    const opt = where(of[i]);
    if (opt && opt.tag === "Some") out.push(opt.value);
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

// Structural membership via Option (R-NO-PROP).
export function find(of, item) {
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i], item)) return Some(of[i]);
  }
  return None;
}
