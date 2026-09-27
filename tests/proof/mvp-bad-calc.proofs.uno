import { type Switch, type Chain, type Flips, End, Link, Flip } from "file:./mvp-app.uno"
import "file:./mvp-app.uno" as app
import "file:./mvp.laws.uno" as laws

proof laws.toggleTwice(value: Switch) {
  calc {
    app.toggle(value: app.toggle(value: value))
    == app.toggle(value: value)
      by definition
    == value
      by definition
  }
}

proof laws.drainEnds(value: Chain) {
  match value {
    End => by definition,
    Link(rest) => laws.drainEnds(value: rest),
  }
}

proof laws.twoFlipsCancel(state: Switch, rest: Flips) {
  calc {
    app.replay(state: state, flips: Flip(rest: Flip(rest: rest)))
    == app.replay(state: app.toggle(value: app.toggle(value: state)), flips: rest)
      by definition
    == app.replay(state: state, flips: rest)
      by congruence(using: laws.toggleTwice(value: state))
  }
}
