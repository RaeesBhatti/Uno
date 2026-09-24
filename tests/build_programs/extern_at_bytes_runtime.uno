import {
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import "uno:managed_storage" as managedStorage

extern "<stdlib.h>" for posix {
  type "size_t" as AllocationSize(value: Int)
  function "malloc" as allocate(capacity: AllocationSize): =Storage
  function "free" as release(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as CompareResult(value: Int)
  type "size_t" as CopySize(value: Int)
  type "void *" as CopyResult
  function "memcpy" as copy(
    destination: *Storage,
    source: *String,
    count: CopySize,
  ): CopyResult
  function "memcmp" as compare(
    left: *Storage,
    right: *String,
    count: CopySize,
  ): CompareResult
}

export function main(): Int {
  let source = "abc"
  let expected = "bc"
  let =raw = allocate(capacity: AllocationSize(value: 4))
  return match managedStorage.observe(storage: raw) {
    NullStorage(=missing) => {
      release(storage: missing)
      produce 1
    },
    PresentStorage(=storage) => {
      copy(
        destination: *storage atBytes 1,
        source: *source atBytes 1,
        count: CopySize(value: 2),
      )
      let equal = compare(
        left: *storage atBytes 1,
        right: *expected atBytes 0,
        count: CopySize(value: 2),
      ).value == 0
      release(storage: storage)
      produce equal ? 42 : 1
    },
  }
}
