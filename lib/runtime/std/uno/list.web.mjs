import { list, listAt, listDrop, Some, None, Ok, eq } from "../../uno_runtime.mjs";
import { Keep, Drop, Less, Equal, Greater } from "./core.web.mjs";

export function map(of, transform) {
  return list(Array.from(of, transform));
}

// Current Uno surface: where returns the closed Filter ADT (Keep | Drop).
export function filter(of, where) {
  const out = [];
  for (const item of of) {
    const decision = where(item);
    if (decision === Keep) out.push(item);
    else if (decision !== Drop) {
      throw new TypeError("list.filter predicate must return Keep or Drop");
    }
  }
  return list(out);
}

export function fold(over, from, withFn) {
  let acc = from;
  for (const item of over) acc = withFn(acc, item);
  return acc;
}

export function rawLength(of) {
  return of.length;
}

export function length(of) {
  return Ok(rawLength(of));
}

export function sort(of, by) {
  const copy = Array.from(of);
  copy.sort((a, b) => {
    const ordering = by(a, b);
    if (ordering === Less) return -1;
    if (ordering === Equal) return 0;
    if (ordering === Greater) return 1;
    throw new TypeError("list.sort comparator must return Less, Equal, or Greater");
  });
  return list(copy);
}

export function head(of) {
  if (of.length === 0) return None;
  return Some(listAt(of, 0));
}

export function prepend(item, onto) {
  return list(onto).prepend(item);
}

export function append(item, onto) {
  return list(onto).append(item);
}

export function reverse(of) {
  return list(Array.from(of).reverse());
}

export function tail(of) {
  return of.length === 0 ? None : Some(listDrop(of, 1));
}

export function last(of) {
  return of.length === 0 ? None : Some(listAt(of, of.length - 1));
}

export function dropLast(of) {
  return of.length === 0 ? list(of) : list(Array.from(of).slice(0, -1));
}

// Structural membership via Option (R-NO-PROP).
export function find(of, item) {
  for (const candidate of of) if (eq(candidate, item)) return Some(candidate);
  return None;
}
