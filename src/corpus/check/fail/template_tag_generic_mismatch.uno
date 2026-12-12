function pick<T>(parts: List<String>, holes: List<T>): T {
  return match parts {
    [] => panic("none"),
    [_, ..._] => match holes | [x, ..._] => x | [] => panic("none"),
  }
}

export function main(): Int {
  let value: Int = pick`a${"not an int"}b`
  return value
}
