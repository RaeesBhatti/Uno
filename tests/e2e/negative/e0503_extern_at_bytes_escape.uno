function cannotReturn(source: String): String {
  return *source atBytes 0
}

export function main(): Int {
  return cannotReturn(source: "abc") == "abc" ? 0 : 1
}
