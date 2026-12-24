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
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  return Ok(match crypto.randomHex(byteCount: 12) {
    Err(_) => 1,
    Ok(random) => try probe(
      root: try requiredRoot(),
      child: try requiredPath(value: "uno-fs-directory-" + random),
    ),
  })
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

function probe(root: Path, child: Path): Result<Int, TestFailure> {
  return Ok(match fs.createDirectoryBeneath(root: root, relative: child) {
    Err(error) => {
      io.eprint(message: "createDirectoryBeneath failed: " + inspect(error))
      produce 2
    },
    Ok(_) => {
      let duplicate = fs.createDirectoryBeneath(root: root, relative: child)
      let traversal = fs.createDirectoryBeneath(
        root: root,
        relative: try requiredPath(value: "../escaped"),
      )
      let nested = fs.createDirectoryBeneath(
        root: root,
        relative: try requiredPath(value: "nested/child"),
      )
      let dot = fs.createDirectoryBeneath(
        root: root,
        relative: try requiredPath(value: "."),
      )
      let sixteen = "aaaaaaaaaaaaaaaa"
      let sixtyFour = sixteen + sixteen + sixteen + sixteen
      let tooLong = fs.createDirectoryBeneath(
        root: root,
        relative: try requiredPath(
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
  })
}

function requiredPath(value: String): Result<Path, TestFailure> {
  return Ok(match path.fromString(value: value) {
    Err(error) => try Err(TestFailure(message: inspect(error))),
    Ok(found) => found,
  })
}

function requiredRoot(): Result<Path, TestFailure> {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => try Err(TestFailure(message: "fixture requires TMPDIR")) }
  return Ok(match path.canonicalize(path: try requiredPath(value: tempRoot)) {
    Err(error) => try Err(TestFailure(message: inspect(error))),
    Ok(found) => found,
  })
}
