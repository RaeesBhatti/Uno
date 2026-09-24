import "uno:string" as string
import { InvalidLength, ShortInput } from "uno:string"

export function main(): Int {
  let present = string.contains(of: "native host leaf", substring: "host")
  let absent = string.contains(of: "native host leaf", substring: "web")
  let empty = string.contains(of: "native host leaf", substring: "")
  let text = "a😀é\nβz"
  let exactPrefix = match string.utf8Prefix(of: text, byteCount: 5) | Ok(value) => value == "a😀" | Err(_) => false
  let splitRejected = match string.utf8Prefix(of: text, byteCount: 2) | Err(InvalidLength) => true | _ => false
  let shortRejected = match string.utf8Prefix(of: text, byteCount: 12) | Err(ShortInput) => true | _ => false
  let negativeRejected = match string.utf8Prefix(of: text, byteCount: -1) | Err(InvalidLength) => true | _ => false

  return present && !absent && empty && string.length(of: text) == 6 && string.utf16Length(of: text) == 7 && string.utf8ByteLength(of: text) == 11 && string.firstUtf8Byte(of: "😀") == 240 && string.fromCodePoint(of: 128512) == "😀" && string.slice(of: text, from: 1, to: 3) == "😀é" && string.utf16ColumnAtUtf8Offset(text, byteOffset: 2) == 1 && string.utf16ColumnAtUtf8Offset(text, byteOffset: 5) == 3 && string.utf16ColumnAtCodePointOffset(text, codePointOffset: 3) == 4 && string.utf8OffsetAtUtf16Position(text, line: 0, character: 2) == 1 && string.utf8OffsetAtUtf16Position(text, line: 0, character: 3) == 5 && string.utf8OffsetAtUtf16Position(text, line: 1, character: 1) == 10 && exactPrefix && splitRejected && shortRejected && negativeRejected ? 0 : 1
}
