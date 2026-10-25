// Shared native/web search semantics and bounded, non-recursive bulk scanning.
import "uno:bytes" as bytes

function repeated(text: String, remaining: Int): String {
  return if (remaining == 0) { produce text } else {
    produce repeated(text: text + text, remaining: match remaining - 1 {
      Ok(value) => value, Err(_) => panic("byte search fixture size underflow"),
    })
  }
}

export function main(): Int {
  let overlap = bytes.fromUtf8(of: "ababa")
  let needle = bytes.fromUtf8(of: "aba")
  if (bytes.indexOf(in: overlap, needle: needle, from: 0) != Some(0)) { return 1 }
  if (bytes.indexOf(in: overlap, needle: needle, from: 1) != Some(2)) { return 2 }
  if (bytes.indexOf(in: overlap, needle: needle, from: 3) != None) { return 3 }
  if (bytes.indexOf(in: overlap, needle: needle, from: -1) != Some(0)) { return 4 }
  if (bytes.indexOf(in: bytes.empty, needle: bytes.empty, from: 0) != Some(0)) { return 5 }
  if (bytes.indexOf(in: overlap, needle: bytes.empty, from: 5) != Some(5)) { return 6 }
  if (bytes.indexOf(in: overlap, needle: bytes.empty, from: 6) != None) { return 7 }
  if (bytes.indexOf(in: overlap, needle: bytes.fromUtf8(of: "ababab"), from: 0) != None) { return 8 }
  let binary = bytes.fromIntList(of: [255, 0, 255, 0, 65])
  if (bytes.indexOf(in: binary, needle: bytes.fromIntList(of: [255, 0]), from: 1) != Some(2)) { return 9 }
  if (bytes.indexOf(in: binary, needle: bytes.fromIntList(of: [0, 65]), from: 0) != Some(3)) { return 10 }
  let utf8 = bytes.fromUtf8(of: "😀λ\n😀")
  if (bytes.indexOf(in: utf8, needle: bytes.fromUtf8(of: "λ"), from: 0) != Some(4)) { return 11 }
  if (bytes.indexOf(in: utf8, needle: bytes.fromUtf8(of: "😀"), from: 1) != Some(7)) { return 12 }
  let large = bytes.fromUtf8(of: repeated(text: "x", remaining: 26))
  if (bytes.length(of: large) != 67108864) { return 13 }
  if (bytes.indexOf(in: large, needle: bytes.u8(of: 10), from: 0) != None) { return 14 }
  if (bytes.indexOf(in: large, needle: bytes.fromUtf8(of: "xy"), from: 67108860) != None) { return 15 }
  if (bytes.indexOf(in: large, needle: bytes.fromUtf8(of: "xx"), from: 67108862) != Some(67108862)) { return 16 }
  return 0
}
