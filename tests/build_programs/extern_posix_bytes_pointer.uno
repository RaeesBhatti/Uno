import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"

extern "<string.h>" for posix {
  type "size_t" as HostSize(value: Int)
  type int as HostStatus(value: Int)
  function "memcmp" as compareBytes(left: *Bytes, right: *Bytes, length: HostSize): HostStatus
}

export function main(): Int {
  let left = bytes.u8List(of: [0, 1, 2, 255])
  let same = bytes.u8List(of: [0, 1, 2, 255])
  let different = bytes.u8List(of: [0, 1, 3, 255])

  return compareBytes(left: *left, right: *same, length: HostSize(value: 4)).value == 0 && compareBytes(left: *left, right: *different, length: HostSize(value: 4)).value != 0 ? 0 : 1
}
