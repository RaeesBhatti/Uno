// C fixes the field types of a `pod` output, but only while the shape stays private.
export type Status = Status(regular: Bool)

extern "./status.h" for posix {
  function "inspect" as inspectFile(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 256) {
      regular: "st_mode" using "S_ISREG"
    }
    failure: nonzero(errno)
  }
}

export function main(): Int {
  return match inspectFile(descriptor: 0) | Ok(_) => 0 | Err(_) => 1
}
