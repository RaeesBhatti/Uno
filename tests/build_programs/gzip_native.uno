import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "posix:env" as env
import "posix:fs" as fs
import "posix:compress/gzip" as gzip
import "posix:path" as path
import "posix:clock" as clock
import "posix:io" as io
import "uno:log"

type TestFailure =
  | TestFailure(message: String)

function required(name: String): Result<String, TestFailure> {
  return Ok(
    match env.get(name) {
      Ok(Some(value)) => value,
      Ok(None) => try Err(TestFailure(message: "missing test environment " + name)),
      Err(error) => try Err(TestFailure(message: error.message)),
    },
  )
}

function compressCases(root: String, names: List<String>): Result<Int, TestFailure> {
  return Ok(
    match names {
      [] => 0,
      [name, ...rest] => {
        let source = match fs.readBytes(
          path: match path.fromString(value: root + "/" + name) {
            Ok(value) => value,
            Err(error) => try Err(TestFailure(message: error.message)),
          },
          maximumBytes: 67108864,
        ) {
          Ok(value) => value,
          Err(error) => try Err(TestFailure(message: error.message)),
        }
        try writeLevels(root, name, source, levels: [1, 6, 9])

        produce try compressCases(root, names: rest)
      },
    },
  )
}

function writeLevels(root: String, name: String, source: Bytes, levels: List<Int>): Result<void, TestFailure> {
  match levels {
    [] => void,
    [value, ...rest] => {
      let level = match gzip.level(value) {
        Ok(value) => value,
        Err(error) => try Err(TestFailure(message: error.message)),
      }
      let compressed = match gzip.compress(bytes: source, level) {
        Ok(value) => value,
        Err(error) => try Err(TestFailure(message: error.message)),
      }
      let destination = match path.fromString(value: root + "/" + name + "." + int.toString(of: value) + ".gz") {
        Ok(value) => value,
        Err(error) => try Err(TestFailure(message: error.message)),
      }
      match fs.writeBytes(path: destination, contents: compressed) {
        Ok(_) => void,
        Err(error) => try Err(TestFailure(message: error.message)),
      }
      try writeLevels(root, name, source, levels: rest)
    },
  }
  return Ok(void)
}

function benchmark(source: Bytes, remaining: Int): Result<void, TestFailure> {
  if (remaining == 0) {
    return Ok(void)
  }

  let level = match gzip.level(value: 6) {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  let compressed = match gzip.compress(bytes: source, level) {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  if (bytes.length(of: compressed) < 18) {
    return Err(TestFailure(message: "truncated gzip"))
  }

  try benchmark(source, remaining: match remaining - 1 | Ok(value) => value | Err(_) => remaining)
  return Ok(void)
}

function repeated(chunk: Bytes, doublings: Int): Bytes {
  if (doublings == 0) {
    return chunk
  }

  return repeated(
    chunk: bytes.concat(left: chunk, right: chunk),
    doublings: match doublings - 1 | Ok(value) => value | Err(_) => doublings,
  )
}

function checks(): Result<Int, TestFailure> {
  let mode = try required(name: "UNO_GZIP_TEST_MODE")
  if (mode == "repeat") {
    try benchmark(source: bytes.fromUtf8(of: "small repeated document"), remaining: 1024)
    return Ok(0)
  }

  if (mode == "missing") {
    let level = match gzip.level(value: 6) {
      Ok(value) => value,
      Err(error) => try Err(TestFailure(message: error.message)),
    }
    return Ok(
      match gzip.compress(bytes: bytes.empty, level) {
        Ok(_) => 1,
        Err(error) => error.message == "gzip.compress: system zlib is unavailable" ? 0 : 2,
      },
    )
  }

  let rejectedZero = match gzip.level(value: 0) | Err(_) => true | Ok(_) => false
  let rejectedTen = match gzip.level(value: 10) | Err(_) => true | Ok(_) => false
  if (!rejectedZero || !rejectedTen) {
    return Ok(3)
  }

  let fastest = match gzip.level(value: 1) {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  let maximum = repeated(chunk: bytes.u8(of: 0), doublings: 26)
  let accepted = match gzip.compress(bytes: maximum, level: fastest) | Ok(_) => true | Err(_) => false
  let oversized = match gzip.compress(bytes: bytes.concat(left: maximum, right: bytes.u8(of: 0)), level: fastest) {
    Err(error) => error.message == "gzip.compress: input must fit within 64 MiB",
    Ok(_) => false,
  }
  if (!accepted || !oversized) {
    return Ok(4)
  }

  let root = try required(name: "UNO_GZIP_TEST_ROOT")
  let result = try compressCases(root, names: ["empty", "small", "html", "random"])
  let sourcePath = match path.fromString(value: root + "/html") {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  let source = match fs.readBytes(path: sourcePath, maximumBytes: 1048576) {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  let start = match clock.monotonicMilliseconds(unused: 0) {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  try benchmark(source, remaining: 100)
  let end = match clock.monotonicMilliseconds(unused: 0) {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  io.print(
    message: "gzip benchmark 100 MiB elapsed_ms=" + int.toString(of: match end - start | Ok(value) => value | Err(_) => end),
  )

  return Ok(result)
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
