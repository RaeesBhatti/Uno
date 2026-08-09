type Status = Status(regular: Bool, size: Int)

extern "./host.h" for posix {
  function "inspect" as inspect(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 512) {
      regular: "st_mode" using "S_ISREG"
      size: "st_size"
      changed: "st_ctime"
    }
    failure: nonzero(errno)
  }
}
