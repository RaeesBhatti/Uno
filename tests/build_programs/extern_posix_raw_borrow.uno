extern "./extern_posix_raw_borrow.h" for posix {
  type "size_t" as HostSize(value: Int)
  type "ssize_t" as HostSignedSize(value: Int)
  type "void *" as Storage
  constant "UNO_TEST_NULL_STORAGE" as nullStorage: Storage
  variable "uno_test_raw_borrow_marker" as marker: Int
  function "uno_test_raw_allocate" as allocate(capacity: HostSize): Storage
  function "uno_test_raw_fill" as fill(destination: *Storage, capacity: HostSize): HostSignedSize
  function "uno_test_raw_sum" as sum(storage: Storage, length: HostSize): Int
  function "uno_test_raw_release" as release(storage: Storage): void
}

type =Buffer =
  | Buffer(storage: Storage)

function releaseBuffer(buffer: =Buffer): void {
  let Buffer(storage) = buffer
  return release(storage)
}

export function main(): Int {
  let storage = 4 |> HostSize |> allocate
  if (storage == nullStorage) {
    return 1
  }

  let =buffer = Buffer(storage)
  let Buffer(raw) = buffer
  let initialized = fill(destination: *raw, capacity: HostSize(value: 4))
  let total = sum(storage: raw, length: HostSize(value: initialized.value))
  let =finished = Buffer(storage: raw)
  releaseBuffer(buffer: finished)
  if (initialized.value == 4 && marker == 17 && total == 10) {
    return 0
  }

  return 2
}
