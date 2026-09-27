import { type Switch, On, Off } from "file:../mvp-app.uno"
import "file:./app.laws.uno" as laws

proof laws.toggleTwice(value: Switch) {
  match value {
    On => by definition,
    Off => by definition,
  }
}
