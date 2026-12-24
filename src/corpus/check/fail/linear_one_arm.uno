// E0419: linear value not consumed on all control-flow paths.
type =File = File(fd: Int)
type IoError = | IoFail

type Switch =
  | On
  | Off

function close(file: =File, seed: Int): Result<void, IoError> {
  let File(fd) = file
  return if (fd == seed) {
    produce Ok(void)
  } else {
    produce Ok(void)
  }
}

function open(seed: Int): =File {
  return File(fd: seed)
}

function use(flag: Switch, seed: Int): Result<void, IoError> {
  let =file = open(seed: seed)
  return if (flag == On) {
    produce close(file: file, seed: seed)
  } else {
    produce Ok(void)
  }
}
