// U+FEFF at the start of a text is an ordinary scalar. A host decoder that takes it
// for a byte-order mark would drop it on one target only.

import "uno:bytes" as bytes
import "uno:log"
import "uno:string" as string
import "uno:text/builder" as builder

type Check = Check(actual: String, expected: String)

let marked: String = "\u{feff}x"

function built(): String {
  return match builder.appendSlice(
    builder: builder.create(maximumBytes: 20, firstAllocationBytes: 1),
    source: marked,
    from: -1,
    to: 100,
  ) {
    LimitExceeded(=owner) => {
      builder.discard(builder: owner)
      produce "limit exceeded"
    },
    Appended(=owner) => match builder.finish(builder: owner) {
      Ok(text) => text,
      Err(error) => inspect(error),
    },
  }
}

export function main(): Int {
  return failures(checks: [
    Check(actual: built(), expected: marked),
    Check(actual: inspect(bytes.toUtf8(of: bytes.fromUtf8(of: marked))), expected: inspect(Some(marked))),
    Check(actual: inspect(string.utf8Prefix(of: marked, byteCount: 4)), expected: inspect(Ok(marked))),
    Check(actual: inspect(string.utf16ColumnAtUtf8Offset(text: marked, byteOffset: 4)), expected: "2"),
  ])
}

function failures(checks: List<Check>): Int {
  return match checks {
    [] => 0,
    [check, ...rest] => {
      if (check.actual != check.expected) {
        log.error(message: "expected " + check.expected + ", found " + check.actual)
      }
      let others = failures(checks: rest)
      produce check.actual == check.expected ? others : 1
    },
  }
}
