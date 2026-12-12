type Token =
  | Token(value: Int)

function eq(left: Token, right: Token): String {
  return left.value == right.value ? "same" : "different"
}

export function main(): Int {
  return Token(value: 1) == Token(value: 2) ? 1 : 0
}
