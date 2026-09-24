// R-LINEAR: open/write/close threading through try.
type =File = File(fd: Int)
type IoError = | IoFail

function close(file: =File, seed: Int): Result<void, IoError> {
  let File(fd) = file
  return if (fd == seed) {
    produce Ok(void)
  } else {
    produce Ok(void)
  }
}

function open(path: String): Result<=File, IoError> {
  return if (path == "") {
    produce Err(IoFail)
  } else {
    produce Ok(File(fd: 1))
  }
}

function writeAll(file: =File, bytes: String): Result<=File, IoError> {
  return if (bytes == "") {
    produce Ok(file)
  } else {
    produce Ok(file)
  }
}

function main(): Result<void, IoError> {
  let =file = try open(path: "x")
  let =out = try writeAll(file: file, bytes: "hi")
  try close(file: out, seed: 0)
  return Ok(void)
}
