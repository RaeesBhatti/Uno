import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"

function doubled(of: Bytes, remaining: Int): Bytes {
  if (remaining == 0) {
    return of
  }

  let next = match remaining - 1 {
    Ok(value) => value,
    Err(_) => panic("slice-retention fixture count invariant"),
  }
  return doubled(of: bytes.concat(left: of, right: of), remaining: next)
}

function tinySlice(byte: Int): Bytes {
  let large = doubled(of: bytes.fromIntList(of: [byte]), remaining: 20)
  return bytes.slice(of: large, from: 524288, to: 524289)
}

export function main(): Int {
  let first = tinySlice(byte: 65)
  let second = tinySlice(byte: 66)

  return bytes.toIntList(of: first) == [65] && bytes.toIntList(of: second) == [66] ? 0 : 1
}
