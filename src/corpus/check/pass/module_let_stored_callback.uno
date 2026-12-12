import "file:./module_let_stored_callback_lib.uno" as cb

let early = cb.store(f: () => later)

let later = 47

export function main(): Int {
  return match early | [_, ..._] => later | [] => 0
}
