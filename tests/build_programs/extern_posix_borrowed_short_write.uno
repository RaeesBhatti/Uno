import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"

type TestError =
  | Host(code: Int)
  | InvalidCount
  | Overflow

extern "./extern_posix_borrowed_short_write.h" for posix {
  type int as Descriptor
  constant "UNO_TEST_SHORT_WRITE_DESCRIPTOR" as descriptor: Descriptor
  function "uno_test_short_write" as shortWrite(descriptor: Descriptor, contents: Bytes): Result<Int, Int> where {
    contents: borrowedBytes
    return: "ssize_t"
    failure: negative(errno)
  }
  function "uno_test_short_write_total" as written(unused: Int): Int
}

function doubled(of: Bytes, remaining: Int): Bytes {
  if (remaining == 0) {
    return of
  }

  let next = match remaining - 1 | Ok(value) => value | Err(_) => panic("short-write fixture count invariant")
  return doubled(of: bytes.concat(left: of, right: of), remaining: next)
}

function writeAll(contents: Bytes, total: Int): Result<Int, TestError> {
  let length = bytes.length(of: contents)
  if (length == 0) {
    return Ok(total)
  }

  return match shortWrite(descriptor, contents) {
    Err(code) => Err(Host(code)),
    Ok(count) => count <= 0 || count > length ? Err(InvalidCount) : (match total + count {
      Err(_) => Err(Overflow),
      Ok(nextTotal) => writeAll(contents: bytes.slice(of: contents, from: count, to: length), total: nextTotal),
    }),
  }
}

export function main(): Int {
  let contents = doubled(of: bytes.fromIntList(of: [0, 1, 2, 3]), remaining: 12)
  let expected = bytes.length(of: contents)

  return match writeAll(contents, total: 0) {
    Err(_) => 1,
    Ok(total) => total == expected && written(unused: 0) == expected ? 0 : 2,
  }
}
