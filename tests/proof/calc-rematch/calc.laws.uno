import { type Shape } from "file:./app.uno"
import "file:./app.uno" as app

export law emptyIsEmpty(s: Shape):
  app.emptyInts(s: s) == app.emptyInts(s: app.flip(s: s))
