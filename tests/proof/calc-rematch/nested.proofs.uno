import { type Shape, Dot, Flag } from "file:./app.uno"
import "file:./nested.laws.uno" as laws

proof laws.tagPair(s: Shape, t: Shape) {
  match s {
    Dot(n) => match t {
      Dot(m) => by definition,
      Flag(b) => by definition,
    },
    Flag(c) => match t {
      Dot(k) => by definition,
      Flag(d) => by definition,
    },
  }
}
