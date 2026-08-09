extern "<stdint.h>" for posix {
  type "int64_t" as Descriptor
  type "intptr_t" as =Handle
  function "host_descriptor" as descriptor(mode: Int): Result<Descriptor, Int> where {
    failure: negative(errno)
  }
  function "host_open" as open(mode: Int): Result<=Handle, Int> where {
    failure: minusOne(errno)
  }
  function "host_close" as close(handle: =Handle): Int
}

function main(): Int {
  return 0
}
