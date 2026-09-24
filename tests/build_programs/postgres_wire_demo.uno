import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:postgres_wire" as wire
import {
  NeedMore,
  Decoded,
  DecodeFailed,
  DataRow,
  ReadyForQuery,
  Idle,
  TextParameter,
} from "uno:postgres_wire"

function append(left: Bytes, right: Bytes): Bytes {
  return bytes.concat(left: left, right: right)
}

let dataRowFrame: Bytes = {
  let body = append(
    left: bytes.i16Be(of: 2),
    right: append(
      left: bytes.i32Be(of: 3),
      right: append(
        left: bytes.fromUtf8(of: "abc"),
        right: bytes.i32Be(of: -1),
      ),
    ),
  )
  produce append(
    left: bytes.u8(of: 68),
    right: append(left: bytes.i32Be(of: 17), right: body),
  )
}

let readyFrame: Bytes = bytes.fromIntList(of: [90, 0, 0, 0, 5, 73])

export function main(): Int {
  let signedI32 = match bytes.readI32Be(of: bytes.i32Be(of: -1), at: 0) {
    Ok(value) => value == -1,
    Err(_) => false,
  }
  if (!signedI32) {
    return 1
  }
  let signedI16 = match bytes.readI16Be(of: bytes.i16Be(of: -2), at: 0) {
    Ok(value) => value == -2,
    Err(_) => false,
  }
  if (!signedI16) {
    return 2
  }

  let row = dataRowFrame
  if (bytes.length(of: row) != 18) {
    return 17
  }
  if (bytes.length(of: readyFrame) != 6) {
    return 18
  }
  if (wire.decode(buffer: bytes.slice(of: row, from: 0, to: 4)) != NeedMore) {
    return 3
  }
  let joined = append(left: row, right: readyFrame)
  if (bytes.length(of: joined) != 24) {
    return 16
  }
  let decodeCode = match wire.decode(buffer: joined) {
    Decoded(message: DataRow(cells: [Some(first), None]), rest) => {
      if (bytes.toUtf8(of: first) != Some("abc")) {
        produce 4
      } else {
        produce match wire.decode(buffer: rest) {
          Decoded(
            message: ReadyForQuery(status: Idle),
            rest: finalRest,
          ) => if (bytes.length(of: finalRest) != 0) {
            produce 5
          } else {
            produce 0
          },
          _ => 6,
        }
      }
    },
    _ => 7,
  }
  if (decodeCode != 0) {
    return decodeCode
  }

  let malformed = bytes.fromIntList(of: [68, 0, 0, 0, 7, 0, 0, 42])
  let malformedRejected = match wire.decode(buffer: malformed) {
    DecodeFailed(_) => true,
    _ => false,
  }
  if (!malformedRejected) {
    return 8
  }

  return match wire.query(
    sql: "SELECT $1",
    parameters: [TextParameter(value: "injected")],
  ) {
    Err(_) => 9,
    Ok(encoded) => if (bytes.readU8(of: encoded, at: 18) != Ok(66)) {
      produce 10
    } else {
      let parameter = bytes.slice(of: encoded, from: 33, to: 41)
      produce if (bytes.toUtf8(of: parameter) != Some("injected")) {
        produce 11
      } else {
        produce 0
      }
    },
  }
}
