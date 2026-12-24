type =Handle =
  | Handle(fd: Int)

function open(fd: Int): =Handle {
  return Handle(fd)
}

function close(handle: =Handle): Int {
  let Handle(fd) = handle
  return fd
}

function ignore<T>(make: (fd: Int) => T): Int {
  return inspect(make) == "" ? 1 : 0
}

export function main(): Int {
  return ignore(make: open)
}
