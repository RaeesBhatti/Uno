import "file:./mylist.uno" as mylist

export function main(): Int {
  return match mylist.p(x: 1, xs: []) | [] => 0 | [_, ..._] => 1
}
