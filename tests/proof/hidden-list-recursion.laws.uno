import { type Nest } from "file:./hidden-list-recursion-app.uno"
import "file:./hidden-list-recursion-app.uno" as app

export law spinReflexive(xs: List<Int>):
  app.spin(xs: xs) == app.spin(xs: xs)
