import "file:./value_if_private_field_helper.uno" as vault

type Switch =
  | On
  | Off

function peek(flag: Switch): Int {
  return (flag == On ? vault.mint() : 1).secret
}

export function main(): Int {
  return peek(flag: On)
}
