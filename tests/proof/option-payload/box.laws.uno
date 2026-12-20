import "file:./app.uno" as app

export law boxStable(o: Option<List<Int>>):
  app.box(o: o) == app.box(o: o)
