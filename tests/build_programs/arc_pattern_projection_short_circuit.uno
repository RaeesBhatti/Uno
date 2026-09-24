type Nested =
  | Box(value: Option<Int>)
  | Empty

function shortList(value: List<Int>): Int {
  return match value | [1, 2] => 0 | [] => 1 | _ => 0
}

function wrongConstructor(value: Nested): Int {
  return match value | Box(Some(1)) => 0 | Empty => 1 | Box(_) => 0
}

export function main(): Int {
  return shortList(value: []) == 1 && wrongConstructor(value: Empty) == 1 ? 42 : 1
}
