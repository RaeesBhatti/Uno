type Status = Status(regular: Bool, size: Int)

extern "./host.h" for posix {
  function "inspect" as inspect(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 512) {
      size: "st_size"
    }
    failure: nonzero(errno)
  }
}
