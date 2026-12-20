import { None, Some } from "file:./tags.uno"
import "file:./scope.laws.uno" as laws

proof laws.sameNothing() {
  by definition
}

proof laws.nothingIsNone() {
  by definition
}

proof laws.classify(o: Option<Int>) {
  match o {
    None => by definition,
    Some(n) => by definition,
  }
}
