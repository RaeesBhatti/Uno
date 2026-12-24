type =Handle =
  | Handle(fd: Int)

function open(fd: Int): =Handle {
  return Handle(fd)
}

function close(handle: =Handle): Int {
  let Handle(fd) = handle
  return fd
}

function discard<T>(value: T): Int {
  return inspect(value) == "" ? 1 : 0
}

function identity<T>(value: T): T {
  return value
}

export function main(): Int {
  let drop: (value: =Handle) => Int = identity(value: discard)
  return drop(value: open(fd: 1))
}
