import { type Level } from "file:./import_access_vault_lib.uno"

function read(levels: List<Option<Level>>): Int {
  return match levels | [Some(Admin(proof)), ..._] => proof | _ => 0
}

export function main(): Int {
  return 0
}
