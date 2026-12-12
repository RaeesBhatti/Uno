type Token =
  | Token(value: Int)

function eq(left: Token, right: Token): Bool {
  return left.value == right.value
}

function lt(left: Token, right: Token): Bool {
  return left.value < right.value
}

export function main(): Int {
  let a = Token(value: 1)
  let b = Token(value: 2)

  return a == b ? 1 : a < b ? 0 : 2
}
