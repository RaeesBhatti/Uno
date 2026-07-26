// Pattern `_` is legal at use sites; unused named payload is E0414.
function f(x: Int): Int {
  x
  return match Some(1) {
    Some(payload) => 0,
    None => 1,
  }
}
