// A live linear binding does not prevent creation of an unrelated closure.
type =File = File(fd: Int)

function open(seed: Int): =File {
  return File(fd: seed)
}

function close(file: =File): Int {
  let File(fd) = file
  return fd
}

function main(): Int {
  let =file = open(seed: 1)
  let identity = (value: Int) => value
  let answer = identity(value: 42)
  let descriptor = close(file: file)
  return descriptor == 1 ? answer : 0
}
