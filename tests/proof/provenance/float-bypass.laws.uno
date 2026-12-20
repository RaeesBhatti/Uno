import { type Foo } from "file:./c.uno"
import { Empty } from "file:./d.uno"

export law dirtyReflexive():
  Empty == Empty
