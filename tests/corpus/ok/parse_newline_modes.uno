// Multi-line record type + multi-line record pattern in a block let +
// wrapped multi-line named import (R-M2-30 Skip context for import braces).
import { type A, B } from "x"

type Token = { hash: String, expires: Int }

function demo(r: Token): Int {
  let { hash, expires } = r
  return expires
}
