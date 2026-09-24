import "uno:bytes"
import "posix:fs"
import "posix:path"
import { type Path } from "posix:path"

export function main(): Int {
  let root = requiredPath(value: ".")
  let regular = requiredPath(value: "README.md")
  let parentEscape = requiredPath(value: "../README.md")
  let symlink = requiredPath(value: "CLAUDE.md")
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
    return 0
  } else {
    return 5
  }
}

function requiredPath(value: String): Path {
  return match path.fromString(value: value) {
    Err(error) => panic(error.message),
    Ok(result) => result,
  }
}
