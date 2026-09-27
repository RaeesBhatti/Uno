import { type Switch, On, Off } from "file:./mvp-app.uno"
import "file:./false.laws.uno" as laws

proof laws.toggleIdentity(value: Switch) {
  match value {
    On => by definition,
    Off => by definition,
  }
}
