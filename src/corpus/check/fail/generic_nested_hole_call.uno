function first<T>(values: List<Option<T>>): T {
  return match values {
    [] => panic("empty"),
    [Some(value), ..._] => value,
    [None, ...rest] => first(values: rest),
  }
}

export function main(): Int {
  return inspect(first(values: [Some("bad"), Some(2)])) == "" ? 1 : 0
}
