extern "<unistd.h>" for posix {
  function close as hostClose(descriptor: Int): Result<void, Int> where {
    failure: nonzero(errno)
  }
}

function main(): Int {
  return 0
}
