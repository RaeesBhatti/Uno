import { type Shape, Dot, Flag } from "file:./app.uno"
import "file:./rematch.laws.uno" as laws

proof laws.tagBounded(s: Shape) {
  match s {
    Dot(n) => match s {
      Dot(m) => by definition,
      Flag(b) => by definition,
    },
    Flag(c) => by definition,
  }
}
