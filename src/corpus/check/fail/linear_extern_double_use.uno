// E0420: extern signatures must expose ownership consumption to the checker.
type =File = File(fd: Int)

extern "posix:test" {
  function open(seed: Int): =File
  function close(file: =File): void
}

function main(): Int {
  let =file = open(seed: 1)
  close(file: file)
  close(file: file)
  return 0
}
