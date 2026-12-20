import { type Shape } from "file:./app.uno"
import "file:./app.uno" as app

export law tagPair(s: Shape, t: Shape):
  [app.tag(s: s), app.tag(s: t)] == [app.tag(s: s), app.tag(s: t)]
