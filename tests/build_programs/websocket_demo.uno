import "uno:bytes"
import "uno:websocket" as websocket
import {
  type WebSocketError,
  RequireMask,
  ForbidMask,
  Decoded,
  DecodeFailed,
  TextFrame,
  Continuation,
  CloseFrame,
  Unmasked,
  Masked,
  BetweenMessages,
  CollectingText,
  MessagePending,
  MessageReady,
  Text,
} from "uno:websocket"

export async function main(): AsyncResult<Int, WebSocketError> {
  let accepted = try await websocket.acceptKey(
    clientKey: "dGhlIHNhbXBsZSBub25jZQ==",
  )
  if (accepted != "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") {
    return Ok(1)
  }
  let maskedHello = bytes.fromIntList(
    of: [129, 133, 55, 250, 33, 61, 127, 159, 77, 81, 88],
  )
  let decodedCode = match websocket.decode(buffer: maskedHello, masking: RequireMask) {
    Decoded(frame: TextFrame(final: true, payload: payload), rest: rest) => {
      if (bytes.toUtf8(of: payload) != Some("Hello") || bytes.length(of: rest) != 0) {
        produce 2
      } else {
        produce 0
      }
    },
    _ => 3,
  }
  if (decodedCode != 0) {
    return Ok(decodedCode)
  }
  let encoded = try websocket.encode(
    frame: TextFrame(final: true, payload: bytes.fromUtf8(of: "Hello")),
    masking: Masked(key: bytes.fromIntList(of: [55, 250, 33, 61])),
  )
  if (bytes.toIntList(of: encoded) != bytes.toIntList(of: maskedHello)) {
    return Ok(5)
  }
  let first = websocket.acceptFrame(
    state: BetweenMessages,
    frame: TextFrame(final: false, payload: bytes.fromUtf8(of: "Hel")),
  )
  let fragmentCode = match first | MessagePending(state: CollectingText(payload: _)) => 0 | _ => 6
  if (fragmentCode != 0) {
    return Ok(fragmentCode)
  }
  let state = match first | MessagePending(value) => value | _ => BetweenMessages
  let completed = websocket.acceptFrame(
    state: state,
    frame: Continuation(final: true, payload: bytes.fromUtf8(of: "lo")),
  )
  let completionCode = match completed {
    MessageReady(state: BetweenMessages, message: Text(value: "Hello")) => 0,
    _ => 7,
  }
  if (completionCode != 0) {
    return Ok(completionCode)
  }
  let invalidClose = websocket.encode(
    frame: CloseFrame(payload: bytes.u8(of: 3)),
    masking: Unmasked,
  )
  let closeCode = match invalidClose | Err(_) => 0 | Ok(_) => 8
  if (closeCode != 0) {
    return Ok(closeCode)
  }
  let unmasked = bytes.fromIntList(of: [129, 1, 65])
  let maskViolation = match websocket.decode(buffer: unmasked, masking: RequireMask) {
    DecodeFailed(_) => 0,
    _ => 9,
  }
  if (maskViolation != 0) {
    return Ok(maskViolation)
  }
  return match websocket.decode(buffer: maskedHello, masking: ForbidMask) {
    DecodeFailed(_) => Ok(0),
    _ => Ok(10),
  }
}
