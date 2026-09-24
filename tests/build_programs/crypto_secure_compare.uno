import "uno:bytes" as bytes
import "uno:crypto" as crypto
import { Same, Different } from "uno:crypto"

export function main(): Int {
  let left = bytes.fromIntList(of: [0, 1, 2, 255])
  let same = bytes.fromIntList(of: [0, 1, 2, 255])
  let changed = bytes.fromIntList(of: [0, 1, 3, 255])
  let shorter = bytes.fromIntList(of: [0, 1, 2])

  return crypto.secureCompare(left, right: same) == Same && crypto.secureCompare(left, right: changed) == Different && crypto.secureCompare(left, right: shorter) == Different ? 0 : 1
}
