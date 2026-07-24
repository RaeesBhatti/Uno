
function freeze(x) { return Object.freeze(x); }
function Ok(value) { return freeze({ tag: "Ok", value }); }
function Err(value) { return freeze({ tag: "Err", value }); }
function Some(value) { return freeze({ tag: "Some", value }); }
const None = freeze({ tag: "None" });
const MIN = 0;
const MAX = 4294967295;

export function fromInt(of) {
  if (!Number.isInteger(of) || of < MIN || of > MAX) return None;
  return Some(of);
}

export function toInt(of) {
  return of;
}

export function toString(of) {
  return String(of);
}
