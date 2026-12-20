import { type Foo } from "file:./b.uno"
import "file:./b.uno" as b

export law same(x: Foo):
  b.k(x: x) == b.j(x: x)

export law bad():
  0 == 1
