import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"

extern "<string.h>" for posix {
  type "size_t" as HostSize(value: Int)
  type int as HostStatus(value: Int)
  function "timingsafe_bcmp" as constantTimeCompare(left: *Bytes, right: *Bytes, length: HostSize): HostStatus
}

export function main(): Int {
  let left = bytes.fromIntList(of: [0, 1, 2, 255])
  let same = bytes.fromIntList(of: [0, 1, 2, 255])
  let different = bytes.fromIntList(of: [0, 1, 3, 255])

  return constantTimeCompare(left: *left, right: *same, length: HostSize(value: 4)).value == 0 && constantTimeCompare(left: *left, right: *different, length: HostSize(value: 4)).value != 0 ? 0 : 1
}
