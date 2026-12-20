import { None, Some } from "file:./tags.uno"
import "file:./mixed.uno" as mixed
import "file:./plain.uno" as plain

export law sameNothing():
  mixed.nothing() == plain.nothing()

export law nothingIsNone():
  mixed.isNone(o: None) == 1

export law classify(o: Option<Int>):
  mixed.isNone(o: o) == mixed.isNone(o: o)
