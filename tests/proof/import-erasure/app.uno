import { type Switch, On, Off } from "file:../mvp-app.uno"
import "file:../mvp-app.uno" as proofOnly
import "file:../mvp-app.uno" as runtimeApp
import "file:./app.laws.uno" as lawRoot
import "file:./app.proofs.uno" as proofRoot
import "file:./effect.uno"

export function main(): Int {
  return 0
}

export function initial(): Switch {
  return On
}

export function runtimeToggle(value: Switch): Switch {
  return runtimeApp.toggle(value)
}
