import {
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:ffi/storage"
import "uno:ffi/storage" as managedStorage

extern "<stdlib.h>" for posix {
  type "size_t" as AllocationSize(value: Int)
  function "malloc" as allocate(capacity: AllocationSize): =Storage
  function "free" as release(storage: =Storage): void
}

export function main(): Int {
  let =raw = allocate(capacity: AllocationSize(value: 1))
  return match managedStorage.observe(storage: raw) {
    NullStorage(=missing) => {
      release(storage: missing)
      produce 1
    },
    PresentStorage(=storage) => {
      release(storage: storage)
      produce 42
    },
  }
}
