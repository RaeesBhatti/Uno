import "file:./a.uno" as a
import "file:./b.uno" as b
import { A, B } from "file:./a.uno"
import { C1 } from "file:./b.uno"

export function main(): Int {
  return match a.makeA() | A => b.k(x: C1) | B => b.j(x: C1)
}
