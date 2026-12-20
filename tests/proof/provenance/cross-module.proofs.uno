import { type Foo, C1, C2, C3, C4 } from "file:./b.uno"
import "file:./a.uno" as a
import "file:./cross-module.laws.uno" as laws

proof laws.same(x: Foo) {
  match x {
    C1 => by definition,
    C2 => by definition,
    C3 => by definition,
    C4 => by definition,
  }
}

proof laws.bad() {
  laws.same(x: a.makeA())
}
