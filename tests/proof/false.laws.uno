import { type Switch } from "file:./mvp-app.uno"
import "file:./mvp-app.uno" as app

export law toggleIdentity(value: Switch):
  app.toggle(value: value) == value
