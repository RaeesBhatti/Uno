// A branch that returns or never completes has no ownership obligations at the
// following join.
import "posix:process"

type =File = File(fd: Int)

type Switch =
  | On
  | Off

function open(seed: Int): =File {
  return File(fd: seed)
}

function close(file: =File): Int {
  let File(fd) = file
  return fd
}

function finish(early: Switch): Int {
  let =file = open(seed: 1)
  if (early == On) {
    return close(file: file)
  }
  return close(file: file)
}

function abortOrFinish(abort: Switch): Int {
  let =file = open(seed: 2)
  if (abort == On) {
    process.exit(code: 1)
  }
  return close(file: file)
}
