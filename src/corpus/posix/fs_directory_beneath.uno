import "posix:env" as fixtureEnv
import "uno:crypto" as crypto
import "posix:fs"
import "posix:io"
import "posix:path" as path
import { type Path } from "posix:path"
import {
  AlreadyExists,
  InvalidInput,
  NotFound,
  SystemError,
} from "posix:system"

export function main(): Int {
  return match crypto.randomHex(byteCount: 12) {
    Err(_) => 1,
    Ok(random) => probe(
      root: requiredRoot(),
      child: requiredPath(value: "uno-fs-directory-" + random),
    ),
  }
}

function probe(root: Path, child: Path): Int {
  return match fs.createDirectoryBeneath(root: root, relative: child) {
    Err(error) => {
      io.eprint(message: "createDirectoryBeneath failed: " + inspect(error))
      produce 2
    },
    Ok(_) => {
      let duplicate = fs.createDirectoryBeneath(root: root, relative: child)
      let traversal = fs.createDirectoryBeneath(
        root: root,
        relative: requiredPath(value: "../escaped"),
      )
      let nested = fs.createDirectoryBeneath(
        root: root,
        relative: requiredPath(value: "nested/child"),
      )
      let dot = fs.createDirectoryBeneath(
        root: root,
        relative: requiredPath(value: "."),
      )
      let sixteen = "aaaaaaaaaaaaaaaa"
      let sixtyFour = sixteen + sixteen + sixteen + sixteen
      let tooLong = fs.createDirectoryBeneath(
        root: root,
        relative: requiredPath(
          value: sixtyFour + sixtyFour + sixtyFour + sixtyFour,
        ),
      )
      let removed = fs.removeEmptyDirectoryBeneath(root: root, relative: child)
      let missing = fs.removeEmptyDirectoryBeneath(root: root, relative: child)
      produce match [duplicate, traversal, nested, dot, tooLong, removed, missing] {
        [
          Err(SystemError(AlreadyExists, _, _, _, _)),
          Err(SystemError(InvalidInput, _, _, _, _)),
          Err(SystemError(InvalidInput, _, _, _, _)),
          Err(SystemError(InvalidInput, _, _, _, _)),
          Err(SystemError(InvalidInput, _, _, _, _)),
          Ok(_),
          Err(SystemError(NotFound, _, _, _, _)),
        ] => 0,
        _ => 3,
      }
    },
  }
}

function requiredPath(value: String): Path {
  return match path.fromString(value: value) {
    Err(error) => panic(inspect(error)),
    Ok(found) => found,
  }
}

function requiredRoot(): Path {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Some(value) => value, None => panic("fixture requires TMPDIR") }
  return match path.canonicalize(path: requiredPath(value: tempRoot)) {
    Err(error) => panic(inspect(error)),
    Ok(found) => found,
  }
}
