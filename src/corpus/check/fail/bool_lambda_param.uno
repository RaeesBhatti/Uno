import "uno:list" as list

export function main(): Int {
  let codes = list.map(over: [1 == 1, 1 == 2], transform: (flag: Bool) => flag ? 1 : 0)
  return match list.head(of: codes) | Some(code) => code | None => 0
}
