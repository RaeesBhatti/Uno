import { type Token } from "file:./nominal_identity_alpha_lib.uno"

export function read(token: Token): Int {
  return token.value
}
