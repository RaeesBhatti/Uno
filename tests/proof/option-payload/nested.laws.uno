import { type Bit } from "file:./app.uno"
import "file:./app.uno" as app

export law flipTwice(o: Option<Bit>):
  app.flip(o: app.flip(o: o)) == o

export law pickStable(o: Option<List<Int>>):
  app.pick(o: o) == app.pick(o: o)
