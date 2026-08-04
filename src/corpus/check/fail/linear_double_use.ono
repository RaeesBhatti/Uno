// E0420: linear value used more than once on a path.
type =File = File(fd: Int)

function close(file: =File, seed: Int): Int {
  let File(fd) = file
  return if (fd < 0) {
    produce seed
  } else {
    produce seed
  }
}

function open(seed: Int): =File {
  return File(fd: seed)
}

function main(): Int {
  let =file = open(seed: 1)
  let a = close(file: file, seed: 1)
  let b = close(file: file, seed: 2)
  return if (b == 0) {
    produce a
  } else {
    produce a
  }
}
