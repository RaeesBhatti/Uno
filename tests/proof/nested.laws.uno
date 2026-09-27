import { type Chain } from "file:./nested-impl.uno"
import "file:./nested-impl.uno" as impl

export law badReflexive(value: Chain, other: Chain):
  impl.bad(value: value, other: other) == impl.bad(value: value, other: other)
