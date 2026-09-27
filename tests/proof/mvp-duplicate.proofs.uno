import { type Switch } from "file:./mvp-app.uno"
import "file:./mvp.laws.uno" as laws

proof laws.toggleTwice(value: Switch) {
  by definition
}

proof laws.toggleTwice(value: Switch) {
  by definition
}
