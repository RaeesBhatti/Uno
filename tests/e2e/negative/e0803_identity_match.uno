function f(o: Option<Int>): Option<Int> {
  return match o | None => None | Some(s) => Some(s)
}
