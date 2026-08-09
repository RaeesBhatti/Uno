import { freeze, Some, None, Ok, eq, setLabels } from "../../ono_runtime.mjs";
import { Keep, Drop, Less, Equal, Greater } from "./core.web.mjs";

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

// Current Ono surface: where returns the closed Filter ADT (Keep | Drop).
export function filter(of, where) {
  const out = [];
  for (let i = 0; i < of.length; i++) {
    const decision = where(of[i]);
    if (decision === Keep) out.push(of[i]);
    else if (decision !== Drop) {
      throw new TypeError("list.filter predicate must return Keep or Drop");
    }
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

export function rawLength(of) {
  return of.length;
}

export function length(of) {
  return Ok(rawLength(of));
}

export function sort(of, by) {
  const copy = of.slice();
  copy.sort((a, b) => {
    const ordering = by(a, b);
    if (ordering === Less) return -1;
    if (ordering === Equal) return 0;
    if (ordering === Greater) return 1;
    throw new TypeError("list.sort comparator must return Less, Equal, or Greater");
  });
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

export function reverse(of) {
  return freezeList(of.slice().reverse());
}

export function tail(of) {
  return of.length === 0 ? None : Some(freezeList(of.slice(1)));
}

export function last(of) {
  return of.length === 0 ? None : Some(of[of.length - 1]);
}

export function dropLast(of) {
  return of.length === 0 ? of : freezeList(of.slice(0, -1));
}

// Structural membership via Option (R-NO-PROP).
export function find(of, item) {
  for (let i = 0; i < of.length; i++) {
    if (eq(of[i], item)) return Some(of[i]);
  }
  return None;
}

setLabels(map, ["over", "transform"]);
setLabels(filter, ["over", "where"]);
setLabels(fold, ["over", "from", "with"]);
setLabels(rawLength, ["of"]);
setLabels(length, ["of"]);
setLabels(sort, ["over", "by"]);
setLabels(head, ["of"]);
setLabels(prepend, ["item", "onto"]);
setLabels(append, ["item", "onto"]);
setLabels(reverse, ["of"]);
setLabels(tail, ["of"]);
setLabels(last, ["of"]);
setLabels(dropLast, ["of"]);
setLabels(find, ["in", "item"]);
