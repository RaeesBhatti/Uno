// E0401: a parameter named like its own function shadows it inside the body.
function items(items: List<Int>): Int {
  return match items { [] => 0, [_, ...rest] => items(items: rest) }
}

export function main(): Int { return items(items: [1]) }
