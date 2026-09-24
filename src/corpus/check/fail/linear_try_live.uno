// E0419: other live linear would leak on the Err path of try.
type =File = File(fd: Int)
type IoError = | IoFail

function open(seed: Int): Result<=File, IoError> {
  return if (seed == 0) {
    produce Err(IoFail)
  } else {
    produce Ok(File(fd: seed))
  }
}

function close(file: =File, seed: Int): Result<void, IoError> {
  let File(fd) = file
  return if (fd == seed) {
    produce Ok(void)
  } else {
    produce Ok(void)
  }
}

function other(seed: Int): Result<void, IoError> {
  return if (seed == 0) {
    produce Ok(void)
  } else {
    produce Ok(void)
  }
}

function main(): Result<void, IoError> {
  let =file = try open(seed: 1)
  try other(seed: 0)
  try close(file: file, seed: 0)
  return Ok(void)
}
