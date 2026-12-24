// An exported function would let other modules read the `Bool` field that C chose.
import "posix:process"

type Status = Status(regular: Bool)

extern "./status.h" for posix {
  function "inspect" as inspectFile(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 256) {
      regular: "st_mode" using "S_ISREG"
    }
    failure: nonzero(errno)
  }
}

export function leak(): Status {
  return match inspectFile(descriptor: 0) | Ok(status) => status | Err(_) => process.exit(code: 1)
}
