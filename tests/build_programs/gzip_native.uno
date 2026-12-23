import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "posix:env" as env
import "posix:fs" as fs
import "posix:compress/gzip" as gzip
import "posix:path" as path
import "posix:clock" as clock
import "posix:io" as io

function required(name: String): String {
  return match env.get(name) | Some(value) => value | None => panic("missing test environment " + name)
}

function compressCases(root: String, names: List<String>): Int {
  return match names {
    [] => 0,
    [name, ...rest] => {
      let source = match fs.readBytes(
        path: match path.fromString(value: root + "/" + name) {
          Ok(value) => value,
          Err(error) => panic(error.message),
        },
        maximumBytes: 67108864,
      ) {
        Ok(value) => value,
        Err(error) => panic(error.message),
      }
      writeLevels(root, name, source, levels: [1, 6, 9])

      produce compressCases(root, names: rest)
    },
  }
}

function writeLevels(root: String, name: String, source: Bytes, levels: List<Int>): void {
  match levels {
    [] => void,
    [value, ...rest] => {
      let level = match gzip.level(value) | Ok(value) => value | Err(error) => panic(error.message)
      let compressed = match gzip.compress(bytes: source, level) {
        Ok(value) => value,
        Err(error) => panic(error.message),
      }
      let destination = match path.fromString(value: root + "/" + name + "." + int.toString(of: value) + ".gz") {
        Ok(value) => value,
        Err(error) => panic(error.message),
      }
      match fs.writeBytes(path: destination, contents: compressed) {
        Ok(_) => void,
        Err(error) => panic(error.message),
      }
      writeLevels(root, name, source, levels: rest)
    },
  }
  return void
}

function benchmark(source: Bytes, remaining: Int): void {
  if (remaining == 0) {
    return void
  }

  let level = match gzip.level(value: 6) | Ok(value) => value | Err(error) => panic(error.message)
  let compressed = match gzip.compress(bytes: source, level) {
    Ok(value) => value,
    Err(error) => panic(error.message),
  }
  if (bytes.length(of: compressed) < 18) {
    return panic("truncated gzip")
  }

  benchmark(
    source,
    remaining: match remaining - 1 | Ok(value) => value | Err(_) => panic("benchmark counter overflow"),
  )
  return void
}

function repeated(chunk: Bytes, doublings: Int): Bytes {
  if (doublings == 0) {
    return chunk
  }

  return repeated(
    chunk: bytes.concat(left: chunk, right: chunk),
    doublings: match doublings - 1 | Ok(value) => value | Err(_) => panic("doubling counter overflow"),
  )
}

export function main(): Int {
  let mode = required(name: "UNO_GZIP_TEST_MODE")
  if (mode == "repeat") {
    benchmark(source: bytes.fromUtf8(of: "small repeated document"), remaining: 1024)
    return 0
  }

  if (mode == "missing") {
    let level = match gzip.level(value: 6) | Ok(value) => value | Err(error) => panic(error.message)
    return match gzip.compress(bytes: bytes.empty, level) {
      Ok(_) => 1,
      Err(error) => error.message == "gzip.compress: system zlib is unavailable" ? 0 : 2,
    }
  }

  let rejectedZero = match gzip.level(value: 0) | Err(_) => true | Ok(_) => false
  let rejectedTen = match gzip.level(value: 10) | Err(_) => true | Ok(_) => false
  if (!rejectedZero || !rejectedTen) {
    return 3
  }

  let fastest = match gzip.level(value: 1) | Ok(value) => value | Err(error) => panic(error.message)
  let maximum = repeated(chunk: bytes.u8(of: 0), doublings: 26)
  let accepted = match gzip.compress(bytes: maximum, level: fastest) | Ok(_) => true | Err(_) => false
  let oversized = match gzip.compress(bytes: bytes.concat(left: maximum, right: bytes.u8(of: 0)), level: fastest) {
    Err(error) => error.message == "gzip.compress: input must fit within 64 MiB",
    Ok(_) => false,
  }
  if (!accepted || !oversized) {
    return 4
  }

  let root = required(name: "UNO_GZIP_TEST_ROOT")
  let result = compressCases(root, names: ["empty", "small", "html", "random"])
  let sourcePath = match path.fromString(value: root + "/html") {
    Ok(value) => value,
    Err(error) => panic(error.message),
  }
  let source = match fs.readBytes(path: sourcePath, maximumBytes: 1048576) {
    Ok(value) => value,
    Err(error) => panic(error.message),
  }
  let start = match clock.monotonicMilliseconds(unused: 0) {
    Ok(value) => value,
    Err(error) => panic(error.message),
  }
  benchmark(source, remaining: 100)
  let end = match clock.monotonicMilliseconds(unused: 0) {
    Ok(value) => value,
    Err(error) => panic(error.message),
  }
  io.print(
    message: "gzip benchmark 100 MiB elapsed_ms=" + int.toString(
      of: match end - start | Ok(value) => value | Err(_) => panic("clock went backwards"),
    ),
  )

  return result
}
