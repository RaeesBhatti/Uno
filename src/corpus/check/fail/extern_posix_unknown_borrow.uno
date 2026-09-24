import { type Bytes } from "uno:bytes"

extern "<unistd.h>" for posix {
  function "write" as hostWrite(contents: Bytes): Result<Int, Int> where {
    contents: retainedBytes
    return: "ssize_t"
    failure: negative(errno)
  }
}

function main(): Int {
  return 0
}
