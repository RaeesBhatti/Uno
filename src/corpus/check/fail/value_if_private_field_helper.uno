export type Token =
  | Token(private secret: Int, label: String)

export function mint(): Token {
  return Token(secret: 1, label: "public")
}
