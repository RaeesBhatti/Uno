// E0422 (§4.1, toolchain request R9): a parameter named like an imported
// module alias would make `bytes.length(...)` mean two different things.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"

function size(bytes: Bytes): Int {
  return bytes.length(of: bytes)
}

export function main(): Int { return size(bytes: bytes.empty) }
