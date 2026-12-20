export type Clean =
  | CleanEmpty
  | CleanFull

export function ignore<T>(x: T): Int {
  return match [x] | [] => 1 | [_, ..._] => 0
}

export function main(): Int {
  return match [ignore(x: CleanEmpty), ignore(x: CleanFull)] | [] => 1 | [first, ..._] => first
}
