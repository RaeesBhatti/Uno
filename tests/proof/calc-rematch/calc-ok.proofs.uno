import { type Shape, Dot, Flag, Up } from "file:./app.uno"
import "file:./app.uno" as app
import "file:./calc.laws.uno" as laws

proof laws.emptyIsEmpty(s: Shape) {
  match s {
    Dot(n) => calc {
      app.emptyInts(s: Dot(n: n))
      == app.emptyInts(s: Flag(b: Up))
        by definition
      == app.emptyInts(s: app.flip(s: Dot(n: n)))
        by definition
    },
    Flag(b) => by definition,
  }
}
