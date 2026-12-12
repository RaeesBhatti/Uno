type Mode =
  | Fast
  | Slow

export type Token =
  | Token(private secret: Int, label: String)

export type Level =
  | Admin(private proof: Int)
  | Guest

export type Public =
  | Public(value: Int)

export function mint(secret: Int): Token {
  return Token(secret, label: "")
}

export function mode(fast: Bool): Int {
  return match fast ? Fast : Slow | Fast => 1 | Slow => 0
}
