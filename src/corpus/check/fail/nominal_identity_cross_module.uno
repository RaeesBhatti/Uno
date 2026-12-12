import "file:./nominal_identity_beta_lib.uno" as beta
import "file:./nominal_identity_gamma_lib.uno" as gamma

export function main(): Int {
  return beta.read(token: gamma.mint(value: 1))
}
