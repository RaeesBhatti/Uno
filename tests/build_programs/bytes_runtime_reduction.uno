import "uno:bytes"
import "uno:u8" as u8
import { OutOfRange } from "uno:core"

export function main(): Int {
  if (([] |> bytes.concatAll |> bytes.toIntList) != []) {
    return 1
  }

  let joined = bytes.concatAll(
    chunks: [bytes.fromIntList(of: [0, 255]), bytes.empty, bytes.fromIntList(of: [1]), bytes.fromIntList(of: [2, 3]), bytes.fromIntList(of: [4])],
  )
  if (bytes.toIntList(of: joined) != [0, 255, 1, 2, 3, 4]) {
    return 2
  }

  let haystack = bytes.fromIntList(of: [0, 1, 0, 1, 0, 255])
  if (bytes.indexOf(in: haystack, needle: bytes.fromIntList(of: [0, 1, 0]), from: -9) != Some(0)) {
    return 3
  }

  if (bytes.indexOf(in: haystack, needle: bytes.fromIntList(of: [0, 1, 0]), from: 1) != Some(2)) {
    return 4
  }

  if (bytes.indexOf(in: haystack, needle: bytes.fromIntList(of: [255]), from: 0) != Some(5)) {
    return 5
  }

  if (bytes.indexOf(in: haystack, needle: bytes.fromIntList(of: [1, 0, 255]), from: 3) != Some(3)) {
    return 6
  }

  if (bytes.indexOf(in: haystack, needle: bytes.fromIntList(of: [0, 1, 0, 1, 0, 255, 0]), from: 0) != None) {
    return 7
  }

  if (bytes.indexOf(in: haystack, needle: bytes.empty, from: 6) != Some(6)) {
    return 8
  }

  if (bytes.indexOf(in: haystack, needle: bytes.empty, from: 7) != None) {
    return 9
  }

  if ((-1 |> bytes.u8 |> bytes.toIntList) != [255] || (256 |> bytes.u8 |> bytes.toIntList) != [0]) {
    return 10
  }

  if ((-2 |> bytes.i16Be |> bytes.toIntList) != [255, 254] || (65537 |> bytes.i16Be |> bytes.toIntList) != [0, 1]) {
    return 11
  }

  if ((-2147483648 |> bytes.i32Be |> bytes.toIntList) != [128, 0, 0, 0] || (4294967297 |> bytes.i32Be |> bytes.toIntList) != [0, 0, 0, 1]) {
    return 12
  }

  if (bytes.readU8(of: haystack, at: -1) != Err(OutOfRange) || bytes.readU8(of: haystack, at: 6) != Err(OutOfRange) || bytes.readU8(of: haystack, at: 5) != Ok(255)) {
    return 13
  }

  if (bytes.readI16Be(of: bytes.fromIntList(of: [128, 0]), at: 0) != Ok(-32768) || bytes.readI16Be(of: bytes.fromIntList(of: [1]), at: 0) != Err(OutOfRange) || bytes.readI16Be(of: haystack, at: -1) != Err(OutOfRange)) {
    return 14
  }

  if (bytes.readI32Be(of: bytes.fromIntList(of: [128, 0, 0, 0]), at: 0) != Ok(-2147483648) || bytes.readI32Be(of: bytes.fromIntList(of: [0, 0, 0]), at: 0) != Err(OutOfRange) || bytes.readI32Be(of: haystack, at: 3) != Err(OutOfRange)) {
    return 15
  }

  let lastByte = match bytes.get(of: haystack, at: 5) | Some(value) => u8.toInt(of: value) | None => -1
  if (lastByte != 255) {
    return 16
  }

  let textView = bytes.slice(of: bytes.fromUtf8(of: "xviewy"), from: 1, to: 5)
  if (bytes.toUtf8(of: textView) != Some("view") || bytes.toIntList(of: textView) != [118, 105, 101, 119] || bytes.readU8(of: textView, at: 3) != Ok(119)) {
    return 17
  }

  return 0
}
