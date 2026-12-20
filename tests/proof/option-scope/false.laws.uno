import "file:./mixed.uno" as mixed
import "file:./plain.uno" as plain

export law plainNothingIsSome():
  mixed.isNone(o: plain.nothing()) == 0
