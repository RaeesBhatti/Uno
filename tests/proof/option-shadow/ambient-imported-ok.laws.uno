import "file:./ambient.uno" as ambient
import { Ok } from "file:./ambient.uno"

export law fortyTwo():
  ambient.twinB(x: Ok(a: 1, b: 42)) == 42
