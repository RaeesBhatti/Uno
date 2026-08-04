// E0421: a false guard falls through, so v1 forbids consuming in guards.
type =File = File(fd: Int)

function close(file: =File): Int {
  let File(fd) = file
  return fd
}

function main(seed: Int): Int {
  let =file = File(fd: seed)
  let answer = match seed {
    n if close(file: file) == n => n,
    _ => 0,
  }
  close(file: file)
  return answer
}
