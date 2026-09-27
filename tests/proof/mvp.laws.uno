import { type Switch, type Chain, type Flips, End, Link, Done, Flip } from "file:./mvp-app.uno"
import "file:./mvp-app.uno" as app

export law toggleTwice(value: Switch):
  app.toggle(value: app.toggle(value: value)) == value

export law drainEnds(value: Chain):
  app.drain(value: value) == End

export law twoFlipsCancel(state: Switch, rest: Flips):
  app.replay(state: state, flips: Flip(rest: Flip(rest: rest)))
  == app.replay(state: state, flips: rest)
