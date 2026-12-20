import "file:./ambient.uno" as ambient
import { Some } from "file:./ambient.uno"

export law fortyTwo():
  ambient.pairB(x: Some(a: 1, b: 42)) == 42
