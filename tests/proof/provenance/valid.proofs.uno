import { type Foo, C1, C2, C3, C4 } from "file:./b.uno"
import "file:./valid.laws.uno" as laws

proof laws.same(x: Foo) {
  match x {
    C1 => by definition,
    C2 => by definition,
    C3 => by definition,
    C4 => by definition,
  }
}
