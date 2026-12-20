import "file:./app.uno" as app

type LocalBad =
  | LocalEmpty
  | LocalFloat(f: Float)

export law ignoresLocal():
  app.ignore(x: LocalEmpty) == 0
