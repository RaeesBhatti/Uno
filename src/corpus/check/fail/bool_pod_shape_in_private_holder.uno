// A private type that stores the shape does not hide its `Bool` field.
type Status = Status(regular: Bool)

type Holder = Holder(statuses: List<Status>)

extern "./status.h" for posix {
  function "inspect" as inspectFile(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 256) {
      regular: "st_mode" using "S_ISREG"
    }
    failure: nonzero(errno)
  }
}

export function leak(): Option<Holder> {
  return match inspectFile(descriptor: 0) | Ok(status) => Some(Holder(statuses: [status])) | Err(_) => None
}
