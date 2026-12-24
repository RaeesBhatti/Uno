import "posix:process"

function pick<T>(parts: List<String>, holes: List<T>): T {
  return match parts {
    [] => process.exit(code: 1),
    [_, ..._] => match holes | [x, ..._] => x | [] => process.exit(code: 1),
  }
}

export function main(): Int {
  let value: Int = pick`a${"not an int"}b`
  return value
}
