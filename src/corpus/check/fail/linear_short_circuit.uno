// E0420: the right operand may be skipped, so it cannot be the sole consumer.
type =File = File(fd: Int)

type Switch =
  | On
  | Off

function close(file: =File): Int {
  let File(fd) = file
  return fd
}

function main(enabled: Switch): Int {
  let =file = File(fd: 1)
  let consumed = enabled == On && close(file: file) > 0
  return consumed ? 1 : 0
}
