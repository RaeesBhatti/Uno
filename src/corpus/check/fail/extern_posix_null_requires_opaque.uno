extern "<stdlib.h>" for posix {
  function malloc as allocate(size: Int): Result<Int, Int> where {
    failure: null(errno)
  }
}

function main(): Int {
  return 0
}
