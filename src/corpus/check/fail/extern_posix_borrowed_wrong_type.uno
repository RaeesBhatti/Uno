extern "<unistd.h>" for posix {
  function write as hostWrite(contents: String): Result<Int, Int> where {
    contents: borrowedBytes
    return: "ssize_t"
    failure: negative(errno)
  }
}

function main(): Int {
  return 0
}
