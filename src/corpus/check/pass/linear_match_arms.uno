// R-LINEAR: match arms all consume; Ok(=file) binder; Result<=File, E>.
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

function useBoth(r: Result<=File, IoError>, seed: Int): Result<void, IoError> {
  return match r {
    Ok(=file) => close(file: file, seed: seed),
    Err(e) => Err(e),
  }
}
