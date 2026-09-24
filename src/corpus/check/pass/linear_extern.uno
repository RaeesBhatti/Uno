// Extern declarations participate in ownership checking just like Uno functions.
type =File = File(fd: Int)

extern "posix:test" {
  function open(seed: Int): =File
  function close(file: =File): Int
}

function main(): Int {
  let =file = open(seed: 1)
  return close(file: file)
}
