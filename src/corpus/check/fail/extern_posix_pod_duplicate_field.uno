type Status = Status(regular: Bool, size: Int)

extern "./host.h" for posix {
  function "inspect" as inspect(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 512) {
      regular: "st_mode" using "S_ISREG"
      regular: "st_flags" using "S_ISREG"
      size: "st_size"
    }
    failure: nonzero(errno)
  }
}
