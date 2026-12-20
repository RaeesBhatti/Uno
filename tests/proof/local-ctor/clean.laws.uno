import { CleanEmpty } from "file:./app.uno"
import "file:./app.uno" as app

export law ignoresClean():
  app.ignore(x: CleanEmpty) == 0
