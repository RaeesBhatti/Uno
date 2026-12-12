import "file:./nominal_identity_beta_lib.uno" as beta

type Token =
  | Token(value: Int)

export function main(): Int {
  return beta.read(token: Token(value: 1))
}
