export function choose(left: Int, right: Int): Option<String> {
  return left > 0 || right > 0 ? Some("yes") : None
}
