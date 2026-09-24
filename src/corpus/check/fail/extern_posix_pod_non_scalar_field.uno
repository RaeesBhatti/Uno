type Status = Status(label: String)

extern "./host.h" for posix {
  function "inspect" as inspect(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 512) {
      label: "st_size"
    }
    failure: nonzero(errno)
  }
}
