import { type Shape } from "file:./app.uno"
import "file:./app.uno" as app

export law tagBounded(s: Shape):
  app.tag(s: s) == app.tag(s: s)
