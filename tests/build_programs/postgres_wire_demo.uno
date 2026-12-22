import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:postgres_wire" as wire
import {
  NeedMore,
  Decoded,
  DecodeFailed,
  NeedMoreAt,
  DecodedAt,
  DecodeFailedAt,
  DataRow,
  ReadyForQuery,
  Idle,
  TextParameter,
  NullParameter,
  BatchStatement,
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

  let queryCode = match wire.query(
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
  if (queryCode != 0) {
    return queryCode
  }

  // Cursor-based decodeAt without slicing remaining tail
  if (wire.decodeAt(buffer: bytes.slice(of: row, from: 0, to: 4), offset: 0) != NeedMoreAt) {
    return 19
  }
  let badOffsetRejected = match wire.decodeAt(buffer: joined, offset: -1) {
    DecodeFailedAt(_) => true,
    _ => false,
  }
  if (!badOffsetRejected) {
    return 20
  }
  let cursorCode = match wire.decodeAt(buffer: joined, offset: 0) {
    DecodedAt(message: DataRow(cells: [Some(first), None]), nextOffset) => {
      if (bytes.toUtf8(of: first) != Some("abc") || nextOffset != 18) {
        produce 21
      } else {
        produce match wire.decodeAt(buffer: joined, offset: nextOffset) {
          DecodedAt(message: ReadyForQuery(status: Idle), nextOffset: endOffset) =>
            if (endOffset != 24 || wire.decodeAt(buffer: joined, offset: endOffset) != NeedMoreAt) {
              produce 22
            } else {
              produce 0
            },
          _ => 23,
        }
      }
    },
    _ => 24,
  }
  if (cursorCode != 0) {
    return cursorCode
  }

  // Pipelined queryBatch encoding
  if (wire.queryBatch(statements: []) != Ok(bytes.empty)) {
    return 25
  }
  return match wire.queryBatch(statements: [
    BatchStatement(sql: "SELECT $1", parameters: [TextParameter(value: "a")]),
    BatchStatement(sql: "SELECT $1", parameters: [NullParameter]),
  ]) {
    Err(_) => 26,
    Ok(batchBytes) => {
      let len = bytes.length(of: batchBytes)
      // Must start with Parse ('P' = 80) and end with single Sync ([83, 0, 0, 0, 4]).
      let tailOk = match len - 5 {
        Err(_) => false,
        Ok(syncAt) => bytes.slice(of: batchBytes, from: syncAt, to: len)
          == bytes.fromIntList(of: [83, 0, 0, 0, 4]),
      }
      produce if (bytes.readU8(of: batchBytes, at: 0) != Ok(80) || !tailOk) {
        produce 27
      } else {
        produce 0
      }
    },
  }
}
