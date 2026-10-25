// Production tooling line splitting, including actual large compiler source.
import "file:../../tools/lib.uno" as tools
import "file:../../src/host_fs.uno" as hostFs
import "uno:list" as list
import "uno:bytes" as bytes

function repeated(text: String, remaining: Int): String {
  return if (remaining == 0) { produce text } else {
    produce repeated(text: text + text, remaining: match remaining - 1 {
      Ok(value) => value, Err(_) => panic("line fixture size underflow"),
    })
  }
}

export function main(): Int {
  if (tools.lines(s: "") != []) { return 1 }
  if (tools.lines(s: "\n") != [""]) { return 2 }
  if (tools.lines(s: "a\n\n") != ["a", ""]) { return 3 }
  if (tools.lines(s: "a\u{D}\nb\u{D}") != ["a", "b\u{D}"]) { return 4 }
  if (tools.lines(s: "😀\nλ\u{D}\n") != ["😀", "λ"]) { return 5 }
  let long = repeated(text: "x", remaining: 20)
  if (tools.lines(s: long) != [long]) { return 6 }
  let source = match hostFs.readText(file: "src/emit_llvm.uno", maximumBytes: 67108864) {
    Err(error) => panic("large source fixture read: " + error.message),
    Ok(text) => text,
  }
  if (bytes.length(of: bytes.fromUtf8(of: source)) < 100000) { return 7 }
  return match list.length(of: tools.lines(s: source)) {
    Err(_) => panic("large source line count overflow"),
    Ok(count) => if (count > 1000) { produce 0 } else { produce 8 },
  }
}
