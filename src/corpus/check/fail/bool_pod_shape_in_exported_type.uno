// An exported type would let other modules read the `Bool` field that C chose.
type Status = Status(regular: Bool)

export type Public = Public(status: Status)

extern "./status.h" for posix {
  function "inspect" as inspectFile(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 256) {
      regular: "st_mode" using "S_ISREG"
    }
    failure: nonzero(errno)
  }
}

export function main(): Int {
  return match inspectFile(descriptor: 0) | Ok(status) => status.regular ? 0 : 1 | Err(_) => 1
}
