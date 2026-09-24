// E0419: an extern-returned resource cannot be discarded.
type =File = File(fd: Int)

extern "posix:test" {
  function open(seed: Int): =File
}

function main(): Int {
  let _ = open(seed: 1)
  return 0
}
