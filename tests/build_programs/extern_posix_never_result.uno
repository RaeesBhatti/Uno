// `memset` may be declared `void`, but not `Never`: it returns, and the call
// would be compiled as if it did not.
import { type =Storage } from "uno:ffi/storage"

extern "<stdlib.h>" for posix {
  type "size_t" as FillSize(value: Int)
  function "malloc" as allocate(size: FillSize): =Storage
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  function "memset" as fill(destination: *Storage, value: FillByte, count: FillSize): Never
}

export function main(): Int {
  let =storage = allocate(size: FillSize(value: 1))
  return fill(destination: *storage, value: FillByte(value: 0), count: FillSize(value: 1))
}
