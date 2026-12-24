// Production tooling line splitting, including actual large compiler source.
import "file:../../tools/lib.uno" as tools
import "file:../../src/host_fs.uno" as hostFs
import "uno:list" as list
import "uno:bytes" as bytes
import "uno:log"

type TestFailure = TestFailure(message: String)

function repeated(text: String, remaining: Int): String {
  return if (remaining == 0) { produce text } else {
    produce repeated(text: text + text, remaining: match remaining - 1 {
      Ok(value) => value, Err(_) => remaining,
    })
  }
}

function checks(): Result<Int, TestFailure> {
  if (tools.lines(s: "") != []) { return Ok(1) }
  if (tools.lines(s: "\n") != [""]) { return Ok(2) }
  if (tools.lines(s: "a\n\n") != ["a", ""]) { return Ok(3) }
  if (tools.lines(s: "a\u{D}\nb\u{D}") != ["a", "b\u{D}"]) { return Ok(4) }
  if (tools.lines(s: "😀\nλ\u{D}\n") != ["😀", "λ"]) { return Ok(5) }
  let long = repeated(text: "x", remaining: 20)
  if (tools.lines(s: long) != [long]) { return Ok(6) }
  let source = match hostFs.readText(file: "src/emit_llvm.uno", maximumBytes: 67108864) {
    Err(error) => try Err(TestFailure(message: "large source fixture read: " + error.message)),
    Ok(text) => text,
  }
  if (bytes.length(of: bytes.fromUtf8(of: source)) < 100000) { return Ok(7) }
  return Ok(match list.length(of: tools.lines(s: source)) {
    Err(_) => try Err(TestFailure(message: "large source line count overflow")),
    Ok(count) => if (count > 1000) { produce 0 } else { produce 8 },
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
