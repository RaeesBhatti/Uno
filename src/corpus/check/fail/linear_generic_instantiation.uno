type =Handle =
  | Handle(fd: Int)

function open(fd: Int): =Handle {
  return Handle(fd)
}

function close(handle: =Handle): Int {
  let Handle(fd) = handle
  return fd
}

type Pair<T> =
  | Pair(left: T, right: T)

function dup<T>(value: T): Pair<T> {
  return Pair(left: value, right: value)
}

export function main(): Int {
  let Pair(=left, =right) = dup(value: open(fd: 1))
  let first = close(handle: left)
  let second = close(handle: right)

  return match first + second | Ok(total) => total | Err(_) => 0
}
