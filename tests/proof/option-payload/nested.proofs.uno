import { type Bit, On, Off } from "file:./app.uno"
import "file:./app.uno" as app
import "file:./nested.laws.uno" as laws

proof laws.flipTwice(o: Option<Bit>) {
  match o {
    None => by definition,
    Some(b) => match b {
      On => by definition,
      Off => by definition,
    },
  }
}

proof laws.pickStable(o: Option<List<Int>>) {
  match o {
    None => by definition,
    Some(v) => calc {
      app.pick(o: Some(v))
      == app.firstOf(xs: v)
        by definition
      == app.pick(o: Some(v))
        by definition
    },
  }
}
