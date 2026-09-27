import { type Chain } from "file:./nested-impl.uno"
import "file:./nested.laws.uno" as laws

proof laws.badReflexive(value: Chain, other: Chain) {
  by definition
}
