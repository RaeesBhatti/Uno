extern "<unistd.h>" for posix {
  function "close" as hostClose(descriptor: Int): Result<Int, Int> where {
    return: "int"
    return: "long"
    failure: minusOne(errno)
    failure: negative(errno)
  }
}

function main(): Int {
  return 0
}
