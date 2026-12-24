import "uno:bytes"
import "posix:fs"
import "posix:path"
import { type Path } from "posix:path"
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let root = try requiredPath(value: ".")
  let regular = try requiredPath(value: "README.md")
  let parentEscape = try requiredPath(value: "../README.md")
  let symlink = try requiredPath(value: "CLAUDE.md")
  let valid = match fs.readBytesBeneath(
    root: root,
    relative: regular,
    maximumBytes: 1048576,
  ) {
    Err(_) => 0,
    Ok(contents) => bytes.length(of: contents),
  }
  let escaped = match fs.readBytesBeneath(
    root: root,
    relative: parentEscape,
    maximumBytes: 1048576,
  ) {
    Err(_) => 1,
    Ok(_) => 0,
  }
  let followed = match fs.readBytesBeneath(
    root: root,
    relative: symlink,
    maximumBytes: 1048576,
  ) {
    Err(_) => 0,
    Ok(_) => 1,
  }
  if (valid > 0 && escaped == 1 && followed == 0) {
    return Ok(0)
  } else {
    return Ok(5)
  }
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}

function requiredPath(value: String): Result<Path, TestFailure> {
  return Ok(match path.fromString(value: value) {
    Err(error) => try Err(TestFailure(message: error.message)),
    Ok(result) => result,
  })
}
