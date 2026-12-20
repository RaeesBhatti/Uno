import { type =Storage } from "uno:managed_storage"

extern "<string.h>" for posix {
  type "size_t" as HostSize(value: Int)
  type int as CInt(value: Int)
  type "void *" as Pointer
  function malloc as allocate(capacity: HostSize): =Storage
  function free as release(storage: =Storage): void
  function memset as fill(destination: *Storage, value: CInt, count: HostSize): Pointer
}

function size(storage: =Storage): Int {
  release(storage)
  return 0
}

function main(): Int {
  let =storage = allocate(capacity: HostSize(value: 8))
  let _ = fill(
    destination: *storage atBytes size(storage),
    value: CInt(value: 0),
    count: HostSize(value: 1),
  )

  return 0
}
