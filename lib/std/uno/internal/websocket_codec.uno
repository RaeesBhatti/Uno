// uno:internal/websocket_codec — RFC 6455 opening-key and one-shot frame codec
// behind `uno:websocket`, which is the public module.
// Socket ownership and scheduling remain in posix:net / browser WebSocket.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError, CryptoError } from "uno:crypto"
import "uno:list"

export type WebSocketError = WebSocketError(message: String)

export type MaskPolicy =
  | RequireMask
  | ForbidMask

/// Whether a frame ends its message (the FIN bit).
export type FrameFinality =
  | FinalFrame
  | MoreFrames

export type Frame =
  | Continuation(final: FrameFinality, payload: Bytes)
  | TextFrame(final: FrameFinality, payload: Bytes)
  | BinaryFrame(final: FrameFinality, payload: Bytes)
  | CloseFrame(payload: Bytes)
  | Ping(payload: Bytes)
  | Pong(payload: Bytes)

export type DecodeStep =
  | NeedMore
  | Decoded(frame: Frame, rest: Bytes)
  | DecodeFailed(error: WebSocketError)

/// Masking is explicit at the codec boundary. Servers must use `Unmasked`;
/// clients provide an independently random four-byte key for every frame.
export type OutboundMask =
  | Unmasked
  | Masked(key: Bytes)

export type Message =
  | Text(value: String)
  | Binary(value: Bytes)

/// Fragment assembly is pure connection state, so a reactor can keep one
/// value per connection without callbacks or hidden mutable buffers.
export type FragmentState =
  | BetweenMessages
  | CollectingText(payload: Bytes)
  | CollectingBinary(payload: Bytes)

export type MessageStep =
  | MessagePending(state: FragmentState)
  | MessageReady(state: FragmentState, message: Message)
  | ControlFrame(state: FragmentState, frame: Frame)
  | MessageFailed(error: WebSocketError)

let websocketGuid: String = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
let maximumPayloadBytes: Int = 16777216

/// Validates the browser key (exactly 16 decoded bytes) and computes the
/// Sec-WebSocket-Accept value mandated by RFC 6455.
export async function acceptKey(
  clientKey: String,
): AsyncResult<String, WebSocketError> {
  return match crypto.decodeBase64(of: clientKey) {
    Err(_) => Err(WebSocketError(message: "invalid Sec-WebSocket-Key base64")),
    Ok(decoded) => if (bytes.length(of: decoded) != 16) {
      produce Err(WebSocketError(message: "Sec-WebSocket-Key must decode to 16 bytes"))
    } else {
      let digest = await crypto.sha1(of: bytes.fromUtf8(of: clientKey + websocketGuid))
      produce match digest {
        Err(CryptoError(message)) => Err(WebSocketError(message: message)),
        Ok(value) => Ok(crypto.encodeBase64(of: value)),
      }
    },
  }
}

/// Non-suspending handshake variant for a server that currently owns a linear
/// reactor. The input is fixed at 60 ASCII bytes after key validation, so this
/// does not introduce unbounded synchronous hashing work.
export function acceptKeySync(clientKey: String): Result<String, WebSocketError> {
  return match crypto.decodeBase64(of: clientKey) {
    Err(_) => Err(WebSocketError(message: "invalid Sec-WebSocket-Key base64")),
    Ok(decoded) => if (bytes.length(of: decoded) != 16) {
      produce Err(WebSocketError(message: "Sec-WebSocket-Key must decode to 16 bytes"))
    } else {
      produce match crypto.sha1Sync(of: bytes.fromUtf8(of: clientKey + websocketGuid)) {
        Err(CryptoError(message)) => Err(WebSocketError(message: message)),
        Ok(value) => Ok(crypto.encodeBase64(of: value)),
      }
    },
  }
}

export function decode(buffer: Bytes, masking: MaskPolicy): DecodeStep {
  if (bytes.length(of: buffer) < 2) {
    return NeedMore
  }
  return match bytes.readU8(of: buffer, at: 0) {
    Err(_) => NeedMore,
    Ok(first) => match bytes.readU8(of: buffer, at: 1) {
      Err(_) => NeedMore,
      Ok(second) => decodeFirst(
        buffer: buffer,
        masking: masking,
        first: first,
        second: second,
      ),
    },
  }
}

/// Encodes one bounded frame. The caller chooses server/client masking
/// explicitly; randomness is not hidden inside this pure protocol function.
export function encode(frame: Frame, masking: OutboundMask): Result<Bytes, WebSocketError> {
  let info = match frame {
    Continuation(final, payload) => FrameInfo(final: final, opcode: 0, payload: payload),
    TextFrame(final, payload) => FrameInfo(final: final, opcode: 1, payload: payload),
    BinaryFrame(final, payload) => FrameInfo(final: final, opcode: 2, payload: payload),
    CloseFrame(payload) => FrameInfo(final: FinalFrame, opcode: 8, payload: payload),
    Ping(payload) => FrameInfo(final: FinalFrame, opcode: 9, payload: payload),
    Pong(payload) => FrameInfo(final: FinalFrame, opcode: 10, payload: payload),
  }
  let length = bytes.length(of: info.payload)
  if (length > maximumPayloadBytes) {
    return Err(WebSocketError(message: "WebSocket payload exceeds 16 MiB limit"))
  }
  if (info.opcode >= 8 && length > 125) {
    return Err(WebSocketError(message: "WebSocket control payload exceeds 125 bytes"))
  }
  if (info.opcode == 8) {
    try validateClosePayload(payload: info.payload)
  }
  let mask = try outboundMask(masking: masking)
  let first = if (info.final == FinalFrame) {
    produce tryAdd(left: 128, right: info.opcode)
  } else {
    produce info.opcode
  }
  let lengthBytes = encodeLength(length: length, masked: match mask | Some(_) => MaskPresent | None => MaskAbsent)
  let wirePayload = match mask {
    None => info.payload,
    Some(key) => applyMask(payload: info.payload, mask: key, at: 0, acc: []),
  }
  let prefix = bytes.concat(left: bytes.u8(of: first), right: lengthBytes)
  return Ok(match mask {
    None => bytes.concat(left: prefix, right: wirePayload),
    Some(key) => bytes.concat(
      left: bytes.concat(left: prefix, right: key),
      right: wirePayload,
    ),
  })
}

/// Applies a decoded frame to the connection's fragmentation state. Text is
/// decoded only after the final continuation so split UTF-8 sequences remain
/// valid and no intermediate DOM/application work is triggered.
export function acceptFrame(state: FragmentState, frame: Frame): MessageStep {
  return match frame {
    Ping(_) => ControlFrame(state: state, frame: frame),
    Pong(_) => ControlFrame(state: state, frame: frame),
    CloseFrame(payload) => match validateClosePayload(payload: payload) {
      Ok(_) => ControlFrame(state: state, frame: frame),
      Err(error) => MessageFailed(error: error),
    },
    TextFrame(final, payload) => match state {
      BetweenMessages => if (final == FinalFrame) {
        produce finishText(payload: payload)
      } else {
        produce MessagePending(state: CollectingText(payload: payload))
      },
      _ => MessageFailed(error: WebSocketError(message: "new data frame during fragmented message")),
    },
    BinaryFrame(final, payload) => match state {
      BetweenMessages => if (final == FinalFrame) {
        produce MessageReady(state: BetweenMessages, message: Binary(value: payload))
      } else {
        produce MessagePending(state: CollectingBinary(payload: payload))
      },
      _ => MessageFailed(error: WebSocketError(message: "new data frame during fragmented message")),
    },
    Continuation(final, payload) => match state {
      BetweenMessages => MessageFailed(error: WebSocketError(message: "continuation without fragmented message")),
      CollectingText(previous) => match appendFragment(previous: previous, next: payload) {
        Err(error) => MessageFailed(error: error),
        Ok(combined) => if (final == FinalFrame) {
          produce finishText(payload: combined)
        } else {
          produce MessagePending(state: CollectingText(payload: combined))
        },
      },
      CollectingBinary(previous) => match appendFragment(previous: previous, next: payload) {
        Err(error) => MessageFailed(error: error),
        Ok(combined) => if (final == FinalFrame) {
          produce MessageReady(state: BetweenMessages, message: Binary(value: combined))
        } else {
          produce MessagePending(state: CollectingBinary(payload: combined))
        },
      },
    },
  }
}

type FrameInfo = FrameInfo(final: FrameFinality, opcode: Int, payload: Bytes)

function finishText(payload: Bytes): MessageStep {
  return match bytes.toUtf8(of: payload) {
    None => MessageFailed(error: WebSocketError(message: "WebSocket text message is not valid UTF-8")),
    Some(value) => MessageReady(state: BetweenMessages, message: Text(value: value)),
  }
}

function appendFragment(previous: Bytes, next: Bytes): Result<Bytes, WebSocketError> {
  return match bytes.length(of: previous) + bytes.length(of: next) {
    Err(_) => Err(WebSocketError(message: "WebSocket fragmented message length overflow")),
    Ok(length) => if (length > maximumPayloadBytes) {
      produce Err(WebSocketError(message: "WebSocket fragmented message exceeds 16 MiB limit"))
    } else {
      produce Ok(bytes.concat(left: previous, right: next))
    },
  }
}

function validateClosePayload(payload: Bytes): Result<void, WebSocketError> {
  let length = bytes.length(of: payload)
  if (length == 1) {
    return Err(WebSocketError(message: "WebSocket close payload cannot contain one byte"))
  }
  if (length == 0) {
    return Ok(void)
  }
  let code = try unsigned16(buffer: payload, at: 0)
  if (!(code >= 1000 && code < 5000 && code != 1004 && code != 1005 &&
    code != 1006 && code != 1015 && !(code >= 1016 && code < 3000))) {
    return Err(WebSocketError(message: "invalid WebSocket close status code"))
  }
  return match bytes.toUtf8(of: bytes.slice(of: payload, from: 2, to: length)) {
    None => Err(WebSocketError(message: "WebSocket close reason is not valid UTF-8")),
    Some(_) => Ok(void),
  }
}

function outboundMask(masking: OutboundMask): Result<Option<Bytes>, WebSocketError> {
  return match masking {
    Unmasked => Ok(None),
    Masked(key) => if (bytes.length(of: key) == 4) {
      produce Ok(Some(key))
    } else {
      produce Err(WebSocketError(message: "WebSocket mask key must contain exactly four bytes"))
    },
  }
}

type MaskBit =
  | MaskPresent
  | MaskAbsent

function encodeLength(length: Int, masked: MaskBit): Bytes {
  let maskBit = if (masked == MaskPresent) { produce 128 } else { produce 0 }
  if (length <= 125) {
    return bytes.u8(of: tryAdd(left: maskBit, right: length))
  }
  if (length <= 65535) {
    return bytes.concat(
      left: bytes.u8(of: tryAdd(left: maskBit, right: 126)),
      right: unsigned16Bytes(value: length),
    )
  }
  return bytes.concat(
    left: bytes.u8(of: tryAdd(left: maskBit, right: 127)),
    right: bytes.concat(
      left: bytes.fromIntList(of: [0, 0, 0, 0]),
      right: unsigned32Bytes(value: length),
    ),
  )
}

function unsigned16Bytes(value: Int): Bytes {
  let high = match value / 256 | Ok(part) => part | Err(_) => panic("WebSocket u16 division invariant")
  let low = match value % 256 | Ok(part) => part | Err(_) => panic("WebSocket u16 modulo invariant")
  return bytes.fromIntList(of: [high, low])
}

function unsigned32Bytes(value: Int): Bytes {
  let high = match value / 65536 | Ok(part) => part | Err(_) => panic("WebSocket u32 division invariant")
  let low = match value % 65536 | Ok(part) => part | Err(_) => panic("WebSocket u32 modulo invariant")
  return bytes.concat(left: unsigned16Bytes(value: high), right: unsigned16Bytes(value: low))
}

function decodeFirst(
  buffer: Bytes,
  masking: MaskPolicy,
  first: Int,
  second: Int,
): DecodeStep {
  if (first >= 128) {
    let withoutFinal = match first - 128 | Ok(value) => value | Err(_) => panic("WebSocket FIN subtraction overflow")
    return decodeHeader(
      buffer: buffer,
      masking: masking,
      final: FinalFrame,
      first: withoutFinal,
      second: second,
    )
  }
  return decodeHeader(
    buffer: buffer,
    masking: masking,
    final: MoreFrames,
    first: first,
    second: second,
  )
}

function decodeHeader(
  buffer: Bytes,
  masking: MaskPolicy,
  final: FrameFinality,
  first: Int,
  second: Int,
): DecodeStep {
  if (first >= 16) {
    return DecodeFailed(error: WebSocketError(message: "WebSocket RSV bits are not supported"))
  }
  let masked = second >= 128
  if ((masking == RequireMask && !masked) || (masking == ForbidMask && masked)) {
    return DecodeFailed(error: WebSocketError(message: "WebSocket mask policy violation"))
  }
  let marker = if (masked) {
    produce match second - 128 | Ok(value) => value | Err(_) => panic("WebSocket mask subtraction overflow")
  } else {
    produce second
  }
  return match payloadLength(buffer: buffer, marker: marker) {
    Err(error) => DecodeFailed(error: error),
    Ok(None) => NeedMore,
    Ok(Some(lengthInfo)) => finishDecode(
      buffer: buffer,
      final: final,
      opcode: first,
      masked: masked ? MaskPresent : MaskAbsent,
      length: lengthInfo.length,
      payloadAt: lengthInfo.payloadAt,
    ),
  }
}

type LengthInfo = LengthInfo(length: Int, payloadAt: Int)

function payloadLength(
  buffer: Bytes,
  marker: Int,
): Result<Option<LengthInfo>, WebSocketError> {
  if (marker <= 125) {
    return Ok(Some(LengthInfo(length: marker, payloadAt: 2)))
  }
  if (marker == 126) {
    if (bytes.length(of: buffer) < 4) {
      return Ok(None)
    }
    return match unsigned16(buffer: buffer, at: 2) {
      Err(error) => Err(error),
      Ok(length) => Ok(Some(LengthInfo(length: length, payloadAt: 4))),
    }
  }
  if (marker != 127) {
    return Err(WebSocketError(message: "invalid WebSocket payload length marker"))
  }
  if (bytes.length(of: buffer) < 10) {
    return Ok(None)
  }
  // The public codec is deliberately capped at 16 MiB. Reject any 64-bit
  // length whose upper 32 bits are nonzero before doing arithmetic.
  return match unsigned32(buffer: buffer, at: 2) {
    Err(error) => Err(error),
    Ok(0) => match unsigned32(buffer: buffer, at: 6) {
      Err(error) => Err(error),
      Ok(length) => Ok(Some(LengthInfo(length: length, payloadAt: 10))),
    },
    Ok(_) => Err(WebSocketError(message: "WebSocket payload exceeds 16 MiB limit")),
  }
}

function finishDecode(
  buffer: Bytes,
  final: FrameFinality,
  opcode: Int,
  masked: MaskBit,
  length: Int,
  payloadAt: Int,
): DecodeStep {
  if (length > maximumPayloadBytes) {
    return DecodeFailed(error: WebSocketError(message: "WebSocket payload exceeds 16 MiB limit"))
  }
  let maskBytes = if (masked == MaskPresent) { produce 4 } else { produce 0 }
  return match payloadAt + maskBytes {
    Err(_) => DecodeFailed(error: WebSocketError(message: "WebSocket length overflow")),
    Ok(dataAt) => match dataAt + length {
      Err(_) => DecodeFailed(error: WebSocketError(message: "WebSocket length overflow")),
      Ok(end) => finishPayload(
        buffer: buffer,
        final: final,
        opcode: opcode,
        masked: masked,
        length: length,
        payloadAt: payloadAt,
        dataAt: dataAt,
        end: end,
      ),
    },
  }
}

function finishPayload(
  buffer: Bytes,
  final: FrameFinality,
  opcode: Int,
  masked: MaskBit,
  length: Int,
  payloadAt: Int,
  dataAt: Int,
  end: Int,
): DecodeStep {
  if (bytes.length(of: buffer) < end) {
    return NeedMore
  }
  if (opcode >= 8 && (final == MoreFrames || length > 125)) {
    return DecodeFailed(error: WebSocketError(message: "invalid fragmented/oversized control frame"))
  }
  let encoded = bytes.slice(of: buffer, from: dataAt, to: end)
  let payload = if (masked == MaskPresent) {
    produce applyMask(
      payload: encoded,
      mask: bytes.slice(of: buffer, from: payloadAt, to: dataAt),
      at: 0,
      acc: [],
    )
  } else {
    produce encoded
  }
  let rest = bytes.slice(of: buffer, from: end, to: bytes.length(of: buffer))
  return match opcode {
    0 => Decoded(frame: Continuation(final: final, payload: payload), rest: rest),
    1 => Decoded(frame: TextFrame(final: final, payload: payload), rest: rest),
    2 => Decoded(frame: BinaryFrame(final: final, payload: payload), rest: rest),
    8 => Decoded(frame: CloseFrame(payload: payload), rest: rest),
    9 => Decoded(frame: Ping(payload: payload), rest: rest),
    10 => Decoded(frame: Pong(payload: payload), rest: rest),
    _ => DecodeFailed(error: WebSocketError(message: "unsupported WebSocket opcode")),
  }
}

function applyMask(
  payload: Bytes,
  mask: Bytes,
  at: Int,
  acc: List<Int>,
): Bytes {
  if (at == bytes.length(of: payload)) {
    return bytes.fromIntList(of: list.reverse(of: acc))
  }
  let value = match bytes.readU8(of: payload, at: at) | Ok(byte) => byte | Err(_) => panic("WebSocket payload index invariant")
  let maskAt = match at % 4 | Ok(index) => index | Err(_) => panic("WebSocket mask modulo invariant")
  let key = match bytes.readU8(of: mask, at: maskAt) | Ok(byte) => byte | Err(_) => panic("WebSocket mask index invariant")
  let next = match at + 1 | Ok(index) => index | Err(_) => panic("WebSocket payload index overflow")
  return applyMask(
    payload: payload,
    mask: mask,
    at: next,
    acc: list.prepend(item: xorByte(left: value, right: key, bit: 1, acc: 0), onto: acc),
  )
}

function xorByte(left: Int, right: Int, bit: Int, acc: Int): Int {
  if (bit > 128) {
    return acc
  }
  let leftSet = match left / bit {
    Err(_) => panic("WebSocket xor division invariant"),
    Ok(value) => match value % 2 | Ok(v) => v | Err(_) => panic("WebSocket xor modulo invariant"),
  }
  let rightSet = match right / bit {
    Err(_) => panic("WebSocket xor division invariant"),
    Ok(value) => match value % 2 | Ok(v) => v | Err(_) => panic("WebSocket xor modulo invariant"),
  }
  let nextAcc = if (leftSet != rightSet) { produce match acc + bit | Ok(v) => v | Err(_) => panic("WebSocket xor overflow") } else { produce acc }
  return match bit * 2 {
    Ok(next) => xorByte(left: left, right: right, bit: next, acc: nextAcc),
    Err(_) => nextAcc,
  }
}

function unsigned16(buffer: Bytes, at: Int): Result<Int, WebSocketError> {
  let a = try byte(buffer: buffer, at: at)
  let b = try byte(buffer: buffer, at: tryAdd(left: at, right: 1))
  return Ok(tryAdd(left: tryMultiply(left: a, right: 256), right: b))
}

function unsigned32(buffer: Bytes, at: Int): Result<Int, WebSocketError> {
  let a = try byte(buffer: buffer, at: at)
  let b = try byte(buffer: buffer, at: tryAdd(left: at, right: 1))
  let c = try byte(buffer: buffer, at: tryAdd(left: at, right: 2))
  let d = try byte(buffer: buffer, at: tryAdd(left: at, right: 3))
  let ab = tryAdd(left: tryMultiply(left: a, right: 256), right: b)
  let abc = tryAdd(left: tryMultiply(left: ab, right: 256), right: c)
  return Ok(tryAdd(left: tryMultiply(left: abc, right: 256), right: d))
}

function byte(buffer: Bytes, at: Int): Result<Int, WebSocketError> {
  return match bytes.readU8(of: buffer, at: at) {
    Ok(value) => Ok(value),
    Err(_) => Err(WebSocketError(message: "WebSocket frame is truncated")),
  }
}

function tryAdd(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => panic("WebSocket integer overflow")
}

function tryMultiply(left: Int, right: Int): Int {
  return match left * right | Ok(value) => value | Err(_) => panic("WebSocket integer overflow")
}
