type Status = Status(regular: Bool)

extern "./host.h" for posix {
  function "inspect" as inspect(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 512) {
      regular: "st_mode" using "S_ISREG()"
    }
    failure: nonzero(errno)
  }
}
