// E0420: the right operand may be skipped, so it cannot be the sole consumer.
type =File = File(fd: Int)

function close(file: =File): Int {
  let File(fd) = file
  return fd
}

function main(enabled: Bool): Int {
  let =file = File(fd: 1)
  let consumed = enabled && close(file: file) > 0
  return consumed ? 1 : 0
}
