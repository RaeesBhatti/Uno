extern "<stdint.h>" for posix {
  type "int64_t" as Status
  function "host_status" as status(mode: Int): Result<Status, Int> where {
    failure: nonzero(errno)
  }
}

function main(): Int {
  return 0
}
