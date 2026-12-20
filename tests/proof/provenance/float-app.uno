import { Clean, Other } from "file:./c.uno"
import { Dirty, Empty } from "file:./d.uno"

export function main(): Int {
  let x = Clean
  let y = Dirty(f: 1.5)

  return match x {
    Clean => match y | Dirty(f) => (f > 1.0 ? 1 : 0) | Empty => 2,
    Other => match Empty | Dirty(_) => 3 | Empty => 4,
  }
}
