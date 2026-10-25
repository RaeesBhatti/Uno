// Two `..._` rests in one pattern (one nested in a constructor) bind nothing;
// the web emitter once declared the same `const` twice (toolchain request R1).
type Item = | Group(members: List<Int>) | Leaf(value: Int)

function describe(items: List<Item>): Int {
  return match items {
    [] => 0,
    [Group([_, ..._]), ..._] => 1,
    [Group([]), ..._] => 2,
    [_, ...rest] => match describe(items: rest) + 3 { Ok(value) => value, Err(_) => panic("count overflow") },
  }
}

export function main(): Int {
  if (describe(items: [Group(members: [1, 2]), Leaf(value: 3)]) != 1) { return 1 }
  if (describe(items: [Group(members: []), Leaf(value: 3)]) != 2) { return 2 }
  if (describe(items: [Leaf(value: 3), Group(members: [4])]) != 4) { return 3 }
  return 0
}
