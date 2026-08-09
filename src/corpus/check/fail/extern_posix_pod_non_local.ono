import { type SystemError } from "posix:system"

extern "./host.h" for posix {
  function "inspect" as inspect(descriptor: Int): Result<SystemError, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 512) {
      kind: "st_mode"
      operation: "st_size"
      subject: "st_size"
      code: "st_size"
      message: "st_size"
    }
    failure: nonzero(errno)
  }
}
