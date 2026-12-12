export type Token =
  | Token(value: Int)

export function mint(value: Int): Token {
  return Token(value)
}
