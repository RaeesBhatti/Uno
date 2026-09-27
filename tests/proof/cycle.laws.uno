import { type Switch } from "file:./mvp-app.uno"
import "file:./mvp-app.uno" as app

export law first(value: Switch):
  app.toggle(value: app.toggle(value: value)) == value

export law second(value: Switch):
  app.toggle(value: app.toggle(value: value)) == value
