import { type Switch } from "file:./mvp-app.uno"
import "file:./cycle.laws.uno" as laws

proof laws.first(value: Switch) {
  laws.second(value: value)
}

proof laws.second(value: Switch) {
  laws.first(value: value)
}
