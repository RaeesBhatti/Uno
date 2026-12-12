import "uno:record" as record

export function main(): Int {
  let getters = [record.get]
  return match getters | [] => 1 | _ => 0
}
