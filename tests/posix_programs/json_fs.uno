import "posix:env" as fixtureEnv
// Portable dynamic JSON over POSIX filesystem I/O.
import "uno:json_value" as json
import "posix:fs"
import "posix:io"
import "posix:path"
import { type Path } from "posix:path"
import "uno:string"
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => try Err(TestFailure(message: "fixture requires TMPDIR")) }
  return Ok(match path.fromString(value: tempRoot + "/uno_posix_json_fs_test.json") {
    Err(e) => {
      io.eprint(message: e.message)
      produce 1
    },
    Ok(filePath) => run(file: filePath),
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

function run(file: Path): Int {
  let raw = "{\"ok\":true,\"n\":42}"
  let writeCode = match fs.writeText(path: file, contents: raw) {
    Err(e) => {
      io.eprint(message: e.message)
      produce 1
    },
    Ok(_) => 0,
  }
  if (!(writeCode == 0)) { return writeCode }

  let text = match fs.readText(path: file, maximumBytes: 1048576) {
    Ok(found) => found,
    Err(e) => {
      io.eprint(message: e.message)
      produce ""
    },
  }
  if (string.length(of: text) == 0) { return 1 }

  return match json.parse(source: text) {
    Err(e) => {
      io.eprint(message: e.message)
      produce 1
    },
    Ok(value) => match json.stringify(value: value) {
      Err(e) => {
        io.eprint(message: e.message)
        produce 1
      },
      Ok(output) => if (string.length(of: output) > 0) {
        io.print(message: "json_fs ok")
        produce 0
      } else {
        produce 1
      },
    },
  }
}
