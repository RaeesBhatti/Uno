// Reports for compiler states that checking has already ruled out.
//
// Emission passes return code as text and thread no error value. A pass that
// meets a state it cannot translate writes a mark where the code would go. The
// emitter looks for a mark in its finished output and returns an error instead
// of that output, so a compiler defect never becomes a program.

import "uno:string"
import "uno:bytes"

// Emitters escape NUL in every literal, so a program cannot spell a mark.
let markStart = "\u{0}uno-defect:"
let markEnd = "\u{0}"

/// Stand-in for code (or for a name) that could not be emitted.
export function mark(reason: String): String {
  return markStart + reason + markEnd
}

/// The reason in the first mark of `output`, if it has one.
export function reasonIn(output: String): Option<String> {
  let contents = bytes.fromUtf8(of: output)
  return match bytes.indexOf(in: contents, needle: bytes.fromUtf8(of: markStart), from: 0) {
    None => None,
    Some(found) => {
      let total = bytes.length(of: contents)
      let start = match found + string.utf8ByteLength(of: markStart) { Ok(value) => value, Err(_) => found }
      let end = match bytes.indexOf(in: contents, needle: bytes.fromUtf8(of: markEnd), from: start) {
        Some(value) => value,
        None => total,
      }
      produce match bytes.toUtf8(of: bytes.slice(of: contents, from: start, to: end)) {
        Some(reason) => Some(reason),
        None => Some("unreadable compiler defect"),
      }
    },
  }
}
