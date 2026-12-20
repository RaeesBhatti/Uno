import "file:./app.uno" as app
import "file:./box.laws.uno" as laws

proof laws.boxStable(o: Option<List<Int>>) {
  match o {
    None => by definition,
    Some(v) => calc {
      app.box(o: Some(v))
      == [[v]]
        by definition
      == app.box(o: Some(v))
        by definition
    },
  }
}
