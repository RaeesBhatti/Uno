extern "<fcntl.h>" for posix {
  type "mode_t" as HostMode(value: Int)
  variadic function open as hostOpen(path: String, flags: Int, mode: HostMode): Int where {
    path: borrowedCString
    return: "int"
  }
}

export function probe(path: String, flags: Int, mode: Int): Int {
  return hostOpen(path, flags, mode: HostMode(value: mode))
}
