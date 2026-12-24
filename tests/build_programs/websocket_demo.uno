// RFC 6455 opening key, masking, fragmentation and rejection through the
// portable codec on both targets.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:websocket" as websocket
import {
  type =FrameDecoder,
  type FrameEvent,
  type Peer,
  type Violation,
  ClientPeer,
  CloseReceived,
  ContinuationFrame,
  DecodeFailed,
  DecoderNeedsInput,
  FrameDecoded,
  Masked,
  FinalFrame,
  type FrameFinality,
  MessageFrame,
  MoreFrames,
  NoCompression,
  PingFrame,
  PingReceived,
  Plain,
  ProtocolViolation,
  ServerPeer,
  TextKind,
  TextMessage,
  Unmasked,
} from "uno:websocket"
import "uno:log"

type TestFailure = TestFailure(message: String)

type Outcome =
  | Waiting
  | Received(event: FrameEvent)
  | Rejected(violation: Violation)

/// The first event the chunks produce, as a connection would read them.
function read(peer: Peer, chunks: List<Bytes>): Outcome {
  return match websocket.decoderConfig(peer: peer, compression: NoCompression, maxPayloadBytes: 1024) {
    Err(error) => Rejected(violation: error.violation),
    Ok(config) => feed(decoder: websocket.startDecoder(config: config), chunks: chunks),
  }
}

function feed(decoder: =FrameDecoder, chunks: List<Bytes>): Outcome {
  return match chunks {
    [] => {
      websocket.discardDecoder(decoder: decoder)
      produce Waiting
    },
    [chunk, ...rest] => match websocket.decode(decoder: websocket.receive(decoder: decoder, chunk: chunk)) {
      DecoderNeedsInput(=next) => feed(decoder: next, chunks: rest),
      FrameDecoded(=next, event) => {
        websocket.discardDecoder(decoder: next)
        produce Received(event: event)
      },
      DecodeFailed(error) => Rejected(violation: error.violation),
    },
  }
}

function encoded(final: FrameFinality, text: String): Result<Bytes, TestFailure> {
  return Ok(match websocket.encodeFrame(
    frame: MessageFrame(kind: TextKind, coding: Plain, final: final, payload: bytes.fromUtf8(of: text)),
    masking: Unmasked,
  ) {
    Ok(frame) => frame,
    Err(error) => try Err(TestFailure(message: error.message)),
  })
}

function checks(): Result<Int, TestFailure> {
  if (websocket.computeAcceptKey(clientKey: "dGhlIHNhbXBsZSBub25jZQ==") != Ok("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")) {
    return Ok(1)
  }

  // RFC 6455 §5.7: "Hello" from a client, whole and split across reads.
  let maskedHello = bytes.u8List(of: [129, 133, 55, 250, 33, 61, 127, 159, 77, 81, 88])
  if (read(peer: ClientPeer, chunks: [maskedHello]) != Received(event: TextMessage(text: "Hello"))) {
    return Ok(2)
  }
  let head = bytes.slice(of: maskedHello, from: 0, to: 4)
  let tail = bytes.slice(of: maskedHello, from: 4, to: 11)
  if (read(peer: ClientPeer, chunks: [head]) != Waiting
    || read(peer: ClientPeer, chunks: [head, tail]) != Received(event: TextMessage(text: "Hello"))) {
    return Ok(3)
  }

  let key = match websocket.maskKey(of: bytes.u8List(of: [55, 250, 33, 61])) {
    Ok(value) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  let masked = websocket.encodeFrame(
    frame: MessageFrame(kind: TextKind, coding: Plain, final: FinalFrame, payload: bytes.fromUtf8(of: "Hello")),
    masking: Masked(key: key),
  )
  if (masked != Ok(maskedHello)) {
    return Ok(4)
  }

  // A fragmented message arrives as one event; a ping between its fragments
  // arrives first.
  let first = try encoded(final: MoreFrames, text: "Hel")
  let last = match websocket.encodeFrame(
    frame: ContinuationFrame(final: FinalFrame, payload: bytes.fromUtf8(of: "lo")),
    masking: Unmasked,
  ) {
    Ok(frame) => frame,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  let ping = match websocket.encodeFrame(frame: PingFrame(payload: bytes.empty), masking: Unmasked) {
    Ok(frame) => frame,
    Err(error) => try Err(TestFailure(message: error.message)),
  }
  if (read(peer: ServerPeer, chunks: [first, last]) != Received(event: TextMessage(text: "Hello"))
    || read(peer: ServerPeer, chunks: [first, ping, last]) != Received(event: PingReceived(payload: bytes.empty))) {
    return Ok(5)
  }

  // Clients must mask and servers must not.
  if (read(peer: ClientPeer, chunks: [try encoded(final: FinalFrame, text: "A")]) != Rejected(violation: ProtocolViolation)
    || read(peer: ServerPeer, chunks: [maskedHello]) != Rejected(violation: ProtocolViolation)) {
    return Ok(6)
  }

  // A Close payload is empty or starts with a two-byte sendable code.
  if (read(peer: ServerPeer, chunks: [bytes.u8List(of: [136, 0])]) != Received(event: CloseReceived(status: None))
    || read(peer: ServerPeer, chunks: [bytes.u8List(of: [136, 1, 3])]) != Rejected(violation: ProtocolViolation)) {
    return Ok(7)
  }
  let reserved = match websocket.closeStatus(code: 1005, reason: "") | Ok(_) => false | Err(_) => true
  return Ok(reserved ? 0 : 8)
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
