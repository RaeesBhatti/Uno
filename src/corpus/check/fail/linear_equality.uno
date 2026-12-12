type =Handle =
  | Handle(fd: Int)

function open(fd: Int): =Handle {
  return Handle(fd)
}

function close(handle: =Handle): Int {
  let Handle(fd) = handle
  return fd
}

function same(left: =Handle, right: =Handle): Int {
  let equal = left == right
  return equal ? 1 : 0
}

export function main(): Int {
  return same(left: open(fd: 1), right: open(fd: 2))
}
