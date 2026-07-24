
function freeze(x) { return Object.freeze(x); }
function Ok(value) { return freeze({ tag: "Ok", value }); }
function Err(value) { return freeze({ tag: "Err", value }); }
function Some(value) { return freeze({ tag: "Some", value }); }
const None = freeze({ tag: "None" });
// R-NO-PROP: range checks return Option (Some keeps the value).
export function intInRange(of, min, max) {
  if (of >= min && of <= max) return Some(of);
  return None;
}

export function uintInRange(of, min, max) {
  if (of >= min && of <= max) return Some(of);
  return None;
}
