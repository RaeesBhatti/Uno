// A return/panic branch has no ownership obligations at the following join.
type =File = File(fd: Int)

function open(seed: Int): =File {
  return File(fd: seed)
}

function close(file: =File): Int {
  let File(fd) = file
  return fd
}

function finish(early: Bool): Int {
  let =file = open(seed: 1)
  if (early) {
    return close(file: file)
  }
  return close(file: file)
}

function abortOrFinish(abort: Bool): Int {
  let =file = open(seed: 2)
  if (abort) {
    panic("aborted")
  }
  return close(file: file)
}
