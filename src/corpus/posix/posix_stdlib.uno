import "posix:env" as fixtureEnv
// End-to-end POSIX standard-library coverage.
import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "posix:path"
import { type Path } from "posix:path"
import "posix:fs"
import "posix:io/fd" as stream
import { type CloseStep, StreamClosed, StreamCloseFailed } from "posix:io/fd"
import "posix:clock"
import "posix:crypto/random"
import "posix:system"
import "uno:log"

type TestFailure = TestFailure(message: String)

function requireClosed(step: CloseStep): Result<void, TestFailure> {
  return Ok(match step {
    StreamClosed => void,
    StreamCloseFailed(error) => try Err(TestFailure(message: "stream close failed: " + error.message)),
  })
}

function writeFixture(pathValue: Path, contents: Bytes): Int {
  return match fs.createWrite(path: pathValue) {
    Err(_) => 10,
    Ok(=file) => {
      let =step = fs.write(file: file, contents: contents)
      produce match step {
        WriteFailed(=next, _, _) => match fs.close(file: next) {
          Ok(_) => 11,
          Err(_) => 12,
        },
        WriteComplete(=next, written) => match fs.close(file: next) {
          Err(_) => 13,
          Ok(_) => if (written == bytes.length(of: contents)) {
            produce 0
          } else {
            produce 14
          },
        },
      }
    },
  }
}

function invalidTextProbe(filePath: Path): Int {
  return match fs.readText(path: filePath, maximumBytes: 4) {
    Ok(_) => 70,
    Err(SystemError(InvalidData, _, _, _, _)) => 0,
    Err(_) => 71,
  }
}

function fileStreamProbe(filePath: Path): Result<Int, TestFailure> {
  return Ok(match fs.openRead(path: filePath) {
    Err(_) => 80,
    Ok(=file) => {
      let =readStream = fs.intoReadStream(file: file)
      let =step = stream.read(stream: readStream, maximumBytes: 4)
      produce match step {
        StreamData(=next, contents) => {
          try requireClosed(step: stream.close(stream: next))
          if (bytes.toIntList(of: contents) == [65, 0, 66, 255]) {
            produce 0
          } else {
            produce 81
          }
        },
        StreamEnd(=next) => {
          try requireClosed(step: stream.close(stream: next))
          produce 82
        },
        StreamReadWouldBlock(=next) => {
          try requireClosed(step: stream.close(stream: next))
          produce 83
        },
        StreamReadFailed(=next, _) => {
          try requireClosed(step: stream.close(stream: next))
          produce 84
        },
      }
    },
  })
}

function checks(): Result<Int, TestFailure> {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => try Err(TestFailure(message: "fixture requires TMPDIR")) }
  let fixture = bytes.u8List(of: [65, 0, 66, 255])
  return Ok(match path.fromString(value: tempRoot + "/uno-posix-stdlib-fixture.bin") {
    Err(_) => 1,
    Ok(filePath) => {
      let wrote = writeFixture(pathValue: filePath, contents: fixture)
      if (wrote != 0) {
        produce wrote
      } else {
        let streamCode = try fileStreamProbe(filePath: filePath)
        if (streamCode != 0) {
          produce streamCode
        } else {
          produce match fs.readBytes(path: filePath, maximumBytes: 4) {
          Err(_) => 20,
          Ok(read) => if (bytes.toIntList(of: read) != [65, 0, 66, 255]) {
            produce 21
          } else {
            let textCode = invalidTextProbe(filePath: filePath)
            if (textCode != 0) {
              produce textCode
            } else {
              produce match random.bytes(count: 32) {
                Err(_) => 40,
                Ok(randomBytes) => if (bytes.length(of: randomBytes) != 32) {
                  produce 41
                } else {
                  produce match clock.monotonicMilliseconds(unused: 0) {
                    Err(_) => 50,
                    Ok(_) => 0,
                  }
                },
              }
            }
          },
          }
        }
      }
    },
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
