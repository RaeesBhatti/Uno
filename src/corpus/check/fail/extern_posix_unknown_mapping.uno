extern "<unistd.h>" for posix {
  function close as hostClose(descriptor: Int): Result<Int, Int> where {
    value: borrowedCString
    failure: minusOne(errno)
  }
}

function main(): Int {
  return 0
}
