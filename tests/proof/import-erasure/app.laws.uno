import { type Switch } from "file:../mvp-app.uno"
import "file:../mvp-app.uno" as proofOnly

export law toggleTwice(value: Switch):
  proofOnly.toggle(value: proofOnly.toggle(value: value)) == value
