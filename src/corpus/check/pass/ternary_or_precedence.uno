export function choose(left: Bool, right: Bool): Option<String> {
  return left || right ? Some("yes") : None
}
