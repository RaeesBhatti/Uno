
function freeze(x) { return Object.freeze(x); }
function Ok(value) { return freeze({ tag: "Ok", value }); }
function Err(value) { return freeze({ tag: "Err", value }); }
function Some(value) { return freeze({ tag: "Some", value }); }
const None = freeze({ tag: "None" });
export function fromInt(of) {
  if (!Number.isInteger(of) || of < 0 || !Number.isSafeInteger(of)) {
    return None;
  }
  return Some(of);
}

export function from(of) {
  return fromInt(of);
}

export function toInt(of) {
  return of;
}

export function toString(of) {
  return String(of);
}
