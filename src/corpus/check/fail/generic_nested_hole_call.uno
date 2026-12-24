import "posix:process"

function first<T>(values: List<Option<T>>): T {
  return match values {
    [] => process.exit(code: 1),
    [Some(value), ..._] => value,
    [None, ...rest] => first(values: rest),
  }
}

export function main(): Int {
  return inspect(first(values: [Some("bad"), Some(2)])) == "" ? 1 : 0
}
