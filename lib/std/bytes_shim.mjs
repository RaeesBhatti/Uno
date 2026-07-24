
function freeze(x) { return Object.freeze(x); }
function Ok(value) { return freeze({ tag: "Ok", value }); }
function Err(value) { return freeze({ tag: "Err", value }); }
function Some(value) { return freeze({ tag: "Some", value }); }
const None = freeze({ tag: "None" });
export const empty = new Uint8Array(0);

export function length(of) {
  return of.byteLength;
}

export function concat(left, right) {
  const out = new Uint8Array(left.byteLength + right.byteLength);
  out.set(left, 0);
  out.set(right, left.byteLength);
  return out;
}

export function slice(of, from, to) {
  return of.slice(from, to);
}

export function fromUtf8(of) {
  return new TextEncoder().encode(of);
}

export function toUtf8(of) {
  try {
    return Some(new TextDecoder("utf-8", { fatal: true }).decode(of));
  } catch {
    return None;
  }
}
