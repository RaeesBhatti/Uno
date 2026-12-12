import "file:./value_if_private_field_helper.uno" as vault

function peek(flag: Bool): Int {
  return (flag ? vault.mint() : 1).secret
}

export function main(): Int {
  return peek(flag: true)
}
