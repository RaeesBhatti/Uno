export type Nest =
  | Done
  | Node(values: List<Nest>)

export function spin(xs: List<Int>): Nest {
  return match xs | [] => Done | [_, ..._] => Node(values: [spin(xs)])
}

export function main(): Int {
  return 0
}
