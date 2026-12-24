// `toString`, `toBool` and `eq` take a Bool only in `uno:bool` itself.
function toString(of: Bool): String {
  return of ? "yes" : "no"
}

export function main(): Int {
  return if (toString(of: true) == "yes") { produce 0 } else { produce 1 }
}
