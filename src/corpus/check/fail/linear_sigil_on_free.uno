// E0418: `=` is only valid on linear types.
type File = File(fd: Int)

function open(seed: Int): =File {
  return File(fd: seed)
}
