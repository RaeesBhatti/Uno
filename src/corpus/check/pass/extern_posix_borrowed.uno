import { type Bytes } from "uno:bytes"

extern "<unistd.h>" for posix {
  type int as Descriptor
  constant "STDOUT_FILENO" as stdoutDescriptor: Descriptor
  function write as hostWrite(descriptor: Descriptor, contents: Bytes): Result<Int, Int> where {
    contents: borrowedBytes
    return: "ssize_t"
    failure: negative(errno)
  }
}

function main(contents: Bytes): Int {
  return match hostWrite(descriptor: stdoutDescriptor, contents) {
    Ok(written) => written,
    Err(code) => code,
  }
}
