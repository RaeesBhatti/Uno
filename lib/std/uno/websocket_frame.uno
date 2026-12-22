// uno:websocket_frame — portable RFC 6455 opening handshake and incremental
// frame codec, including the wire side of RFC 7692 permessage-deflate.
//
// This module owns protocol math only. It never inflates or deflates (a
// compressed message is delivered as `CompressedMessage`), never draws random
// bytes (callers supply handshake and masking keys), and never touches a
// socket. `posix:websocket` adds those three.

import "uno:byte_builder" as byteBuilder
import { type =ByteBuilder, Appended, BuilderFailed } from "uno:byte_builder"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import "uno:http" as http
import {
  type Header,
  type HttpError,
  type Request,
  type Response,
  Get,
  Http11,
  RequestReady,
} from "uno:http"
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string
import "uno:u32" as u32
import "uno:websocket" as websocket

/// Largest payload limit a decoder accepts and largest payload a frame can
/// carry (64 MiB, the byte builder's own ceiling).
export let maximumPayloadBytes: Int = 67108864

/// Why a connection must be failed. `violationCloseCode` maps each to the
/// RFC 6455 §7.4.1 status that the failing endpoint sends.
export type Violation =
  | ProtocolViolation
  | InvalidPayload
  | MessageTooBig

export type FrameError = FrameError(violation: Violation, message: String)

export type MessageKind = | TextKind | BinaryKind

/// Whether permessage-deflate was negotiated. Without it every RSV bit is a
/// protocol violation; with it RSV1 marks the first frame of a compressed
/// message.
export type Compression = | NoCompression | PerMessageDeflate

/// Who sent the bytes being decoded: clients must mask, servers must not.
export type Peer = | ClientPeer | ServerPeer

/// A close status that may appear on the wire: a sendable code and a reason of
/// at most 123 UTF-8 bytes.
export type CloseStatus = CloseStatus(private code: Int, private reason: String)

/// Four key bytes as one big-endian word. RFC 6455 §5.3 requires a fresh,
/// unpredictable key for every client frame.
export type MaskKey = MaskKey(private word: U32)

export type Masking =
  | Unmasked
  | Masked(key: MaskKey)

export type Frame =
  /// The first (or only) frame of a message. `compressed` sets RSV1 and must
  /// only be used after negotiating `PerMessageDeflate`.
  | MessageFrame(kind: MessageKind, compressed: Bool, final: Bool, payload: Bytes)
  | ContinuationFrame(final: Bool, payload: Bytes)
  | PingFrame(payload: Bytes)
  | PongFrame(payload: Bytes)
  | CloseFrame(status: Option<CloseStatus>)

export type FrameEvent =
  | TextMessage(text: String)
  | BinaryMessage(payload: Bytes)
  /// A complete RSV1 message still in its RFC 7692 encoding. The caller must
  /// inflate it under its own output bound and validate text as UTF-8.
  | CompressedMessage(kind: MessageKind, payload: Bytes)
  | PingReceived(payload: Bytes)
  | PongReceived(payload: Bytes)
  /// The peer's Close frame. The decoder ignores everything after it.
  | CloseReceived(status: Option<CloseStatus>)

export type DecoderConfig = DecoderConfig(
  private peer: Peer,
  private compression: Compression,
  private maxPayloadBytes: Int,
)

/// Incremental decoder and fragment reassembler for one connection. It holds
/// unconsumed input plus the message being assembled, whose storage grows with
/// the bytes received rather than with the length a header declares.
export type =FrameDecoder = FrameDecoder(
  private config: DecoderConfig,
  private input: Bytes,
  private at: Int,
  private state: =DecoderState,
)

export type =DecodeStep =
  /// Every buffered byte that can be decoded has been; call `receive`.
  | DecoderNeedsInput(decoder: =FrameDecoder)
  | FrameDecoded(decoder: =FrameDecoder, event: FrameEvent)
  /// The connection must be failed. The decoder is already released.
  | DecodeFailed(error: FrameError)

type =DecoderState =
  | BetweenFrames(assembly: =Assembly)
  /// `remaining` payload bytes of the current data frame are outstanding.
  /// `masking` is rotated so its first key byte masks the next payload byte.
  | InsideFrame(
    message: =PartialMessage,
    final: Bool,
    remaining: Int,
    masking: Masking,
  )
  | AfterClose

type =Assembly =
  | NoMessage
  | Fragmented(message: =PartialMessage)

/// `declaredBytes` sums the lengths of the message's frame headers so far.
type =PartialMessage = PartialMessage(
  kind: MessageKind,
  compressed: Bool,
  declaredBytes: Int,
  builder: =ByteBuilder,
)

type FrameHeader = FrameHeader(
  opcode: Opcode,
  final: Bool,
  length: Int,
  masking: Masking,
  payloadAt: Int,
)

type Opcode =
  | ContinuationOpcode
  | MessageOpcode(kind: MessageKind, compressed: Bool)
  | PingOpcode
  | PongOpcode
  | CloseOpcode

// ---------------------------------------------------------------------------
// Close status and errors

/// Validate a status for a Close frame. Codes outside 1000..4999, reserved
/// codes that must not be sent (1004, 1005, 1006, 1015) and codes no
/// specification has assigned (1016..2999) are rejected.
export function closeStatus(code: Int, reason: String): Result<CloseStatus, FrameError> {
  if (!((code >= 1000 && code <= 1003) || (code >= 1007 && code <= 1014)
    || (code >= 3000 && code <= 4999))) {
    return Err(violation(message: "invalid WebSocket close code " + int.toString(of: code)))
  }
  if (string.utf8ByteLength(of: reason) > 123) {
    return Err(violation(message: "WebSocket close reason exceeds 123 bytes"))
  }
  return Ok(CloseStatus(code: code, reason: reason))
}

export function closeCode(of: CloseStatus): Int {
  return of.code
}

export function closeReason(of: CloseStatus): String {
  return of.reason
}

/// The status an endpoint sends when it fails the connection for `error`.
export function failureStatus(error: FrameError): CloseStatus {
  return CloseStatus(
    code: match error.violation {
      ProtocolViolation => 1002,
      InvalidPayload => 1007,
      MessageTooBig => 1009,
    },
    reason: "",
  )
}

function violation(message: String): FrameError {
  return FrameError(violation: ProtocolViolation, message: message)
}

let byteOrderMark: Bytes = bytes.fromIntList(of: [239, 187, 191])

/// Decode a complete text payload.
export function textFromPayload(payload: Bytes): Result<String, FrameError> {
  return match bytes.toUtf8(of: payload) {
    None => Err(FrameError(
      violation: InvalidPayload,
      message: "WebSocket text is not valid UTF-8",
    )),
    // The web runtime's decoder strips a leading byte order mark, which RFC
    // 6455 text must keep. Three missing bytes identify exactly that case.
    Some(text) => if (bytes.slice(of: payload, from: 0, to: 3) == byteOrderMark
      && string.utf8ByteLength(of: text) < bytes.length(of: payload)) {
      produce Ok("\u{FEFF}" + text)
    } else {
      produce Ok(text)
    },
  }
}

// ---------------------------------------------------------------------------
// Encoding

/// Validate exactly four key bytes.
export function maskKey(of: Bytes): Result<MaskKey, FrameError> {
  if (bytes.length(of: of) != 4) {
    return Err(violation(message: "WebSocket masking key must contain exactly four bytes"))
  }
  return Ok(MaskKey(word: wordAt(of: of, at: 0)))
}

/// Encode one frame. Text payload bytes are not checked here because a UTF-8
/// sequence may legitimately span fragments.
export function encodeFrame(frame: Frame, masking: Masking): Result<Bytes, FrameError> {
  return match frame {
    MessageFrame(kind, compressed, final, payload) => encodeParts(
      first: sum(
        left: finalBit(final: final),
        right: sum(
          left: if (compressed) { produce 64 } else { produce 0 },
          right: match kind | TextKind => 1 | BinaryKind => 2,
        ),
      ),
      payload: payload,
      maximumBytes: maximumPayloadBytes,
      masking: masking,
    ),
    ContinuationFrame(final, payload) => encodeParts(
      first: finalBit(final: final),
      payload: payload,
      maximumBytes: maximumPayloadBytes,
      masking: masking,
    ),
    CloseFrame(status) => encodeParts(
      first: 136,
      payload: match status {
        None => bytes.empty,
        Some(CloseStatus(code, reason)) => bytes.concat(
          left: bytes.i16Be(of: code),
          right: bytes.fromUtf8(of: reason),
        ),
      },
      maximumBytes: 125,
      masking: masking,
    ),
    PingFrame(payload) => encodeParts(
      first: 137,
      payload: payload,
      maximumBytes: 125,
      masking: masking,
    ),
    PongFrame(payload) => encodeParts(
      first: 138,
      payload: payload,
      maximumBytes: 125,
      masking: masking,
    ),
  }
}

function finalBit(final: Bool): Int {
  return if (final) { produce 128 } else { produce 0 }
}

function encodeParts(
  first: Int,
  payload: Bytes,
  maximumBytes: Int,
  masking: Masking,
): Result<Bytes, FrameError> {
  let length = bytes.length(of: payload)
  if (length > maximumBytes) {
    return Err(FrameError(
      violation: MessageTooBig,
      message: "WebSocket frame payload exceeds " + int.toString(of: maximumBytes) + " bytes",
    ))
  }
  return Ok(match masking {
    Unmasked => bytes.concat(
      left: headerBytes(first: first, length: length, maskBit: 0),
      right: payload,
    ),
    Masked(key) => bytes.concat(
      left: bytes.concat(
        left: headerBytes(first: first, length: length, maskBit: 128),
        right: bytes.i32Be(of: u32.toInt(of: key.word)),
      ),
      right: byteBuilder.finish(builder: appendMasked(
        builder: builderFor(maximumBytes: length),
        source: payload,
        at: 0,
        end: length,
        key: key.word,
      )),
    ),
  })
}

function headerBytes(first: Int, length: Int, maskBit: Int): Bytes {
  if (length <= 125) {
    return bytes.fromIntList(of: [first, sum(left: maskBit, right: length)])
  }
  if (length <= 65535) {
    return bytes.concat(
      left: bytes.fromIntList(of: [first, sum(left: maskBit, right: 126)]),
      right: bytes.i16Be(of: length),
    )
  }
  return bytes.concat(
    left: bytes.fromIntList(of: [first, sum(left: maskBit, right: 127), 0, 0, 0, 0]),
    right: bytes.i32Be(of: length),
  )
}

function builderFor(maximumBytes: Int): =ByteBuilder {
  return match byteBuilder.create(maximumBytes: maximumBytes) {
    Ok(=builder) => builder,
    Err(_) => panic("WebSocket payload builder capacity invariant"),
  }
}

/// Append `source[at..end)` XORed with `key`, whose first byte masks
/// `source[at]`: four bytes per step, then the last one to three.
function appendMasked(
  builder: =ByteBuilder,
  source: Bytes,
  at: Int,
  end: Int,
  key: U32,
): =ByteBuilder {
  let left = difference(left: end, right: at)
  if (left >= 4) {
    let word = u32.bitXor(left: wordAt(of: source, at: at), right: key)
    return match byteBuilder.appendU32Be(builder: builder, value: u32.toInt(of: word)) {
      Appended(=next) => appendMasked(
        builder: next,
        source: source,
        at: sum(left: at, right: 4),
        end: end,
        key: key,
      ),
      BuilderFailed(=failed, _) => overfilled(builder: failed),
    }
  }
  if (left <= 0) {
    return builder
  }
  // Rotated by one byte, the key's low octet masks this payload byte and its
  // high octet masks the next.
  let nextKey = u32.rotateLeft(of: key, by: 8)
  let masked = u32.bitAnd(
    left: u32.bitXor(left: narrow(of: byteAt(of: source, at: at)), right: nextKey),
    right: narrow(of: 255),
  )
  return match byteBuilder.appendU8(builder: builder, value: u32.toInt(of: masked)) {
    Appended(=next) => appendMasked(
      builder: next,
      source: source,
      at: sum(left: at, right: 1),
      end: end,
      key: nextKey,
    ),
    BuilderFailed(=failed, _) => overfilled(builder: failed),
  }
}

function overfilled(builder: =ByteBuilder): =ByteBuilder {
  byteBuilder.discard(builder: builder)
  return panic("WebSocket payload exceeded its validated length")
}

// ---------------------------------------------------------------------------
// Decoding

/// `maxPayloadBytes` (1 through `maximumPayloadBytes`) bounds each data frame
/// and each reassembled message as sent on the wire.
export function decoderConfig(
  peer: Peer,
  compression: Compression,
  maxPayloadBytes: Int,
): Result<DecoderConfig, FrameError> {
  if (maxPayloadBytes < 1 || maxPayloadBytes > maximumPayloadBytes) {
    return Err(FrameError(
      violation: MessageTooBig,
      message: "WebSocket maxPayloadBytes must be between 1 and 67108864",
    ))
  }
  return Ok(DecoderConfig(
    peer: peer,
    compression: compression,
    maxPayloadBytes: maxPayloadBytes,
  ))
}

export function startDecoder(config: DecoderConfig): =FrameDecoder {
  return FrameDecoder(
    config: config,
    input: bytes.empty,
    at: 0,
    state: BetweenFrames(assembly: NoMessage),
  )
}

/// Release a decoder and any message it was assembling.
export function discardDecoder(decoder: =FrameDecoder): void {
  let FrameDecoder(_, _, _, =state) = decoder
  return match state {
    BetweenFrames(=assembly) => discardAssembly(assembly: assembly),
    InsideFrame(=message, _, _, _) => discardMessage(message: message),
    AfterClose => void,
  }
}

function discardAssembly(assembly: =Assembly): void {
  return match assembly {
    NoMessage => void,
    Fragmented(=message) => discardMessage(message: message),
  }
}

function discardMessage(message: =PartialMessage): void {
  let PartialMessage(_, _, _, =builder) = message
  return byteBuilder.discard(builder: builder)
}

/// Add bytes read from the connection, then call `decode` until it returns
/// `DecoderNeedsInput`. At that point at most one incomplete header or control
/// frame is buffered, so appending the next read copies little beyond itself.
export function receive(decoder: =FrameDecoder, chunk: Bytes): =FrameDecoder {
  let FrameDecoder(config, input, at, =state) = decoder
  let length = bytes.length(of: input)
  return FrameDecoder(
    config: config,
    input: if (at == length) {
      produce chunk
    } else {
      produce bytes.concat(left: bytes.slice(of: input, from: at, to: length), right: chunk)
    },
    at: 0,
    state: state,
  )
}

/// Produce the next event. Fragments and partial frames are absorbed; control
/// frames between fragments are delivered as they arrive.
export function decode(decoder: =FrameDecoder): =DecodeStep {
  let FrameDecoder(config, input, at, =state) = decoder
  return match state {
    AfterClose => DecoderNeedsInput(decoder: FrameDecoder(
      config: config,
      input: bytes.empty,
      at: 0,
      state: AfterClose,
    )),
    InsideFrame(=message, final, remaining, masking) => {
      let available = difference(left: bytes.length(of: input), right: at)
      let taken = if (available < remaining) { produce available } else { produce remaining }
      let next = sum(left: at, right: taken)
      let =grown = appendPayload(
        message: message,
        source: input,
        at: at,
        end: next,
        masking: masking,
      )
      produce if (taken < remaining) {
        produce DecoderNeedsInput(decoder: FrameDecoder(
          config: config,
          input: bytes.empty,
          at: 0,
          state: InsideFrame(
            message: grown,
            final: final,
            remaining: difference(left: remaining, right: taken),
            masking: advanceMasking(masking: masking, by: taken),
          ),
        ))
      } else if (final) {
        produce finishMessage(
          decoder: FrameDecoder(
            config: config,
            input: input,
            at: next,
            state: BetweenFrames(assembly: NoMessage),
          ),
          message: grown,
        )
      } else {
        produce decode(decoder: FrameDecoder(
          config: config,
          input: input,
          at: next,
          state: BetweenFrames(assembly: Fragmented(message: grown)),
        ))
      }
    },
    BetweenFrames(=assembly) => match readHeader(config: config, input: input, at: at) {
      Err(error) => {
        discardAssembly(assembly: assembly)
        produce DecodeFailed(error: error)
      },
      Ok(None) => DecoderNeedsInput(decoder: FrameDecoder(
        config: config,
        input: input,
        at: at,
        state: BetweenFrames(assembly: assembly),
      )),
      Ok(Some(header)) => match header.opcode {
        ContinuationOpcode => match assembly {
          NoMessage => DecodeFailed(error: violation(
            message: "WebSocket continuation without a fragmented message",
          )),
          Fragmented(=message) => match continueMessage(
            message: message,
            header: header,
            maxPayloadBytes: config.maxPayloadBytes,
          ) {
            Err(error) => DecodeFailed(error: error),
            Ok(=inside) => decode(decoder: FrameDecoder(
              config: config,
              input: input,
              at: header.payloadAt,
              state: inside,
            )),
          },
        },
        MessageOpcode(kind, compressed) => match assembly {
          Fragmented(=message) => {
            discardMessage(message: message)
            produce DecodeFailed(error: violation(
              message: "WebSocket message started before the previous one finished",
            ))
          },
          NoMessage => decode(decoder: FrameDecoder(
            config: config,
            input: input,
            at: header.payloadAt,
            state: InsideFrame(
              message: PartialMessage(
                kind: kind,
                compressed: compressed,
                declaredBytes: header.length,
                builder: builderFor(maximumBytes: if (header.final) {
                  produce header.length
                } else {
                  produce config.maxPayloadBytes
                }),
              ),
              final: header.final,
              remaining: header.length,
              masking: header.masking,
            ),
          )),
        },
        // `readHeader` reports a control frame only once it is complete.
        PingOpcode => FrameDecoded(
          decoder: FrameDecoder(
            config: config,
            input: input,
            at: sum(left: header.payloadAt, right: header.length),
            state: BetweenFrames(assembly: assembly),
          ),
          event: PingReceived(payload: controlPayload(input: input, header: header)),
        ),
        PongOpcode => FrameDecoded(
          decoder: FrameDecoder(
            config: config,
            input: input,
            at: sum(left: header.payloadAt, right: header.length),
            state: BetweenFrames(assembly: assembly),
          ),
          event: PongReceived(payload: controlPayload(input: input, header: header)),
        ),
        CloseOpcode => {
          discardAssembly(assembly: assembly)
          produce match parseClose(payload: controlPayload(input: input, header: header)) {
            Err(error) => DecodeFailed(error: error),
            Ok(status) => FrameDecoded(
              decoder: FrameDecoder(
                config: config,
                input: bytes.empty,
                at: 0,
                state: AfterClose,
              ),
              event: CloseReceived(status: status),
            ),
          }
        },
      },
    },
  }
}

function continueMessage(
  message: =PartialMessage,
  header: FrameHeader,
  maxPayloadBytes: Int,
): Result<=DecoderState, FrameError> {
  let PartialMessage(kind, compressed, declaredBytes, =builder) = message
  let total = sum(left: declaredBytes, right: header.length)
  if (total > maxPayloadBytes) {
    byteBuilder.discard(builder: builder)
    return Err(tooBig(maxPayloadBytes: maxPayloadBytes))
  }
  return Ok(InsideFrame(
    message: PartialMessage(
      kind: kind,
      compressed: compressed,
      declaredBytes: total,
      builder: builder,
    ),
    final: header.final,
    remaining: header.length,
    masking: header.masking,
  ))
}

function appendPayload(
  message: =PartialMessage,
  source: Bytes,
  at: Int,
  end: Int,
  masking: Masking,
): =PartialMessage {
  let PartialMessage(kind, compressed, declaredBytes, =builder) = message
  let =grown = match masking {
    Masked(key) => appendMasked(
      builder: builder,
      source: source,
      at: at,
      end: end,
      key: key.word,
    ),
    Unmasked => match byteBuilder.appendBytes(
      builder: builder,
      data: bytes.slice(of: source, from: at, to: end),
    ) {
      Appended(=next) => next,
      BuilderFailed(=failed, _) => overfilled(builder: failed),
    },
  }
  return PartialMessage(
    kind: kind,
    compressed: compressed,
    declaredBytes: declaredBytes,
    builder: grown,
  )
}

function advanceMasking(masking: Masking, by: Int): Masking {
  return match masking {
    Unmasked => Unmasked,
    Masked(key) => Masked(key: MaskKey(word: u32.rotateLeft(
      of: key.word,
      by: match by % 4 {
        Ok(1) => 8,
        Ok(2) => 16,
        Ok(3) => 24,
        _ => 0,
      },
    ))),
  }
}

function finishMessage(decoder: =FrameDecoder, message: =PartialMessage): =DecodeStep {
  let PartialMessage(kind, compressed, _, =builder) = message
  let payload = byteBuilder.finish(builder: builder)
  if (compressed) {
    return FrameDecoded(
      decoder: decoder,
      event: CompressedMessage(kind: kind, payload: payload),
    )
  }
  return match kind {
    BinaryKind => FrameDecoded(decoder: decoder, event: BinaryMessage(payload: payload)),
    TextKind => match textFromPayload(payload: payload) {
      Ok(text) => FrameDecoded(decoder: decoder, event: TextMessage(text: text)),
      Err(error) => {
        discardDecoder(decoder: decoder)
        produce DecodeFailed(error: error)
      },
    },
  }
}

function controlPayload(input: Bytes, header: FrameHeader): Bytes {
  let end = sum(left: header.payloadAt, right: header.length)
  return match header.masking {
    Unmasked => bytes.slice(of: input, from: header.payloadAt, to: end),
    Masked(key) => byteBuilder.finish(builder: appendMasked(
      builder: builderFor(maximumBytes: header.length),
      source: input,
      at: header.payloadAt,
      end: end,
      key: key.word,
    )),
  }
}

function parseClose(payload: Bytes): Result<Option<CloseStatus>, FrameError> {
  let length = bytes.length(of: payload)
  if (length == 0) {
    return Ok(None)
  }
  if (length == 1) {
    return Err(violation(message: "WebSocket close payload cannot contain one byte"))
  }
  let reason = match textFromPayload(payload: bytes.slice(of: payload, from: 2, to: length)) {
    Ok(text) => Ok(text),
    Err(_) => Err(FrameError(
      violation: InvalidPayload,
      message: "WebSocket close reason is not valid UTF-8",
    )),
  }
  let text = try reason
  let status = try closeStatus(code: shortAt(of: payload, at: 0), reason: text)
  return Ok(Some(status))
}

/// `None` while the header, or the payload of a control frame, is incomplete.
/// Everything the first two bytes decide is rejected without waiting for more.
function readHeader(
  config: DecoderConfig,
  input: Bytes,
  at: Int,
): Result<Option<FrameHeader>, FrameError> {
  let available = difference(left: bytes.length(of: input), right: at)
  if (available < 2) {
    return Ok(None)
  }
  let first = byteAt(of: input, at: at)
  let second = byteAt(of: input, at: sum(left: at, right: 1))
  let final = first >= 128
  let opcode = try readOpcode(
    bits: if (final) { produce difference(left: first, right: 128) } else { produce first },
    compression: config.compression,
  )
  let masked = second >= 128
  let marker = if (masked) {
    produce difference(left: second, right: 128)
  } else {
    produce second
  }
  try checkMasking(peer: config.peer, masked: masked)
  let control = match opcode {
    ContinuationOpcode => false,
    MessageOpcode(_, _) => false,
    PingOpcode => true,
    PongOpcode => true,
    CloseOpcode => true,
  }
  if (control && !final) {
    return Err(violation(message: "WebSocket control frame is fragmented"))
  }
  if (control && marker > 125) {
    return Err(violation(message: "WebSocket control payload exceeds 125 bytes"))
  }
  let keyOffset = if (marker <= 125) {
    produce 2
  } else if (marker == 126) {
    produce 4
  } else {
    produce 10
  }
  let headerLength = if (masked) {
    produce sum(left: keyOffset, right: 4)
  } else {
    produce keyOffset
  }
  if (available < headerLength) {
    return Ok(None)
  }
  let length = try payloadLength(
    input: input,
    at: sum(left: at, right: 2),
    marker: marker,
    // Control frames have their own bound, checked above.
    maxPayloadBytes: if (control) { produce 125 } else { produce config.maxPayloadBytes },
  )
  if (control && available < sum(left: headerLength, right: length)) {
    return Ok(None)
  }
  return Ok(Some(FrameHeader(
    opcode: opcode,
    final: final,
    length: length,
    masking: if (masked) {
      produce Masked(key: MaskKey(word: wordAt(of: input, at: sum(left: at, right: keyOffset))))
    } else {
      produce Unmasked
    },
    payloadAt: sum(left: at, right: headerLength),
  )))
}

/// `bits` is the first header byte without FIN: RSV1-3 then the opcode.
function readOpcode(bits: Int, compression: Compression): Result<Opcode, FrameError> {
  if (bits >= 64 && compression == NoCompression) {
    return Err(violation(message: "WebSocket RSV1 is set without permessage-deflate"))
  }
  return match bits {
    0 => Ok(ContinuationOpcode),
    1 => Ok(MessageOpcode(kind: TextKind, compressed: false)),
    2 => Ok(MessageOpcode(kind: BinaryKind, compressed: false)),
    65 => Ok(MessageOpcode(kind: TextKind, compressed: true)),
    66 => Ok(MessageOpcode(kind: BinaryKind, compressed: true)),
    8 => Ok(CloseOpcode),
    9 => Ok(PingOpcode),
    10 => Ok(PongOpcode),
    _ => Err(violation(message: "WebSocket frame has an invalid opcode or RSV bits")),
  }
}

function checkMasking(peer: Peer, masked: Bool): Result<void, FrameError> {
  return match peer {
    ClientPeer => if (masked) {
      produce Ok(void)
    } else {
      produce Err(violation(message: "WebSocket client frame is not masked"))
    },
    ServerPeer => if (masked) {
      produce Err(violation(message: "WebSocket server frame is masked"))
    } else {
      produce Ok(void)
    },
  }
}

/// RFC 6455 §5.2: the minimal encoding is mandatory and the most significant
/// bit of a 64-bit length must be 0.
function payloadLength(
  input: Bytes,
  at: Int,
  marker: Int,
  maxPayloadBytes: Int,
): Result<Int, FrameError> {
  let overlong = violation(message: "WebSocket payload length is not minimally encoded")
  let length = if (marker <= 125) {
    produce marker
  } else if (marker == 126) {
    produce shortAt(of: input, at: at)
  } else {
    produce u32.toInt(of: wordAt(of: input, at: sum(left: at, right: 4)))
  }
  if (marker == 126 && length <= 125) {
    return Err(overlong)
  }
  if (marker == 127) {
    let high = u32.toInt(of: wordAt(of: input, at: at))
    if (high >= 2147483648) {
      return Err(violation(message: "WebSocket payload length has its most significant bit set"))
    }
    if (high > 0) {
      return Err(tooBig(maxPayloadBytes: maxPayloadBytes))
    }
    if (length <= 65535) {
      return Err(overlong)
    }
  }
  if (length > maxPayloadBytes) {
    return Err(tooBig(maxPayloadBytes: maxPayloadBytes))
  }
  return Ok(length)
}

function tooBig(maxPayloadBytes: Int): FrameError {
  return FrameError(
    violation: MessageTooBig,
    message: "WebSocket message exceeds " + int.toString(of: maxPayloadBytes) + " bytes",
  )
}

// ---------------------------------------------------------------------------
// Server handshake

/// Why a request cannot be upgraded; `upgradeRefusal` builds the answer.
export type UpgradeError =
  | InvalidUpgrade(message: String)
  | UnsupportedVersion

/// `headers` are the extra 101 response headers for
/// `posix:http_server.switchProtocol`, which writes the status line, Date and
/// Connection itself.
export type ServerUpgrade = ServerUpgrade(headers: List<Header>, compression: Compression)

/// `Sec-WebSocket-Accept` for a `Sec-WebSocket-Key`, which must be the base64
/// of exactly 16 bytes.
export function computeAcceptKey(clientKey: String): Result<String, UpgradeError> {
  return match websocket.acceptKeySync(clientKey: clientKey) {
    Ok(accept) => Ok(accept),
    Err(error) => Err(InvalidUpgrade(message: error.message)),
  }
}

/// Validate a client's opening handshake and build the 101 headers.
/// `PerMessageDeflate` accepts the extension when the client offers it on
/// usable terms; the result says whether it did.
///
/// Browsers send WebSocket requests cross-origin with cookies attached, so a
/// server that authenticates by cookie must also check `Origin` first.
export function serverUpgradeResponse(
  request: Request,
  compression: Compression,
): Result<ServerUpgrade, UpgradeError> {
  if (request.method != Get || request.version != Http11) {
    return Err(InvalidUpgrade(message: "WebSocket upgrade requires an HTTP/1.1 GET"))
  }
  // Bytes after the head are frames. If an intermediary took them for a request
  // body instead, the two would disagree about where the request ends.
  if (bytes.length(of: request.body) > 0
    || http.getHeader(headers: request.headers, name: "content-length") != None
    || http.getHeader(headers: request.headers, name: "transfer-encoding") != None) {
    return Err(InvalidUpgrade(message: "WebSocket upgrade request must not declare a body"))
  }
  let upgrade = try requiredHeader(headers: request.headers, name: "upgrade")
  let connection = try requiredHeader(headers: request.headers, name: "connection")
  if (findToken(value: upgrade, token: "websocket") == None
    || findToken(value: connection, token: "upgrade") == None) {
    return Err(InvalidUpgrade(message: "request does not ask for a WebSocket upgrade"))
  }
  let version = try requiredHeader(headers: request.headers, name: "sec-websocket-version")
  if (version != "13") {
    return Err(UnsupportedVersion)
  }
  let key = try requiredHeader(headers: request.headers, name: "sec-websocket-key")
  let accept = try computeAcceptKey(clientKey: key)
  let base = [
    fixedHeader(name: "upgrade", value: "websocket"),
    fixedHeader(name: "sec-websocket-accept", value: accept),
  ]
  // Declining an extension is always valid, so offers that are repeated across
  // header lines, which `uno:http` cannot enumerate, are declined.
  let offers = match http.getSingleHeader(
    headers: request.headers,
    name: "sec-websocket-extensions",
  ) {
    Ok(Some(value)) => value,
    Ok(None) => "",
    Err(_) => "",
  }
  let agreed = match compression {
    NoCompression => None,
    PerMessageDeflate => negotiatePerMessageDeflate(offers: offers),
  }
  return Ok(match agreed {
    None => ServerUpgrade(headers: base, compression: NoCompression),
    Some(terms) => ServerUpgrade(
      headers: list.append(
        item: fixedHeader(name: "sec-websocket-extensions", value: terms),
        onto: base,
      ),
      compression: PerMessageDeflate,
    ),
  })
}

/// The HTTP response that refuses an upgrade: 426 naming the supported version,
/// or 400.
export function upgradeRefusal(error: UpgradeError): Response {
  let answer = match error {
    UnsupportedVersion => http.response(
      status: 426,
      reason: "Upgrade Required",
      headers: [
        fixedHeader(name: "upgrade", value: "websocket"),
        fixedHeader(name: "sec-websocket-version", value: "13"),
      ],
      body: bytes.empty,
    ),
    InvalidUpgrade(_) => http.response(
      status: 400,
      reason: "Bad Request",
      headers: [],
      body: bytes.empty,
    ),
  }
  return match answer {
    Ok(response) => response,
    Err(_) => panic("WebSocket refusal response invariant"),
  }
}

function requiredHeader(headers: List<Header>, name: String): Result<String, UpgradeError> {
  return match http.getSingleHeader(headers: headers, name: name) {
    Ok(Some(value)) => Ok(value),
    Ok(None) => Err(InvalidUpgrade(message: "WebSocket upgrade is missing " + name)),
    Err(error) => Err(InvalidUpgrade(message: error.message)),
  }
}

function fixedHeader(name: String, value: String): Header {
  return match http.header(name: name, value: value) {
    Ok(header) => header,
    Err(_) => panic("WebSocket handshake header invariant"),
  }
}

/// The first element of a comma-separated list that is `token`, ignoring case.
function findToken(value: String, token: String): Option<String> {
  return findListItem(items: string.split(of: value, separator: ","), token: token)
}

function findListItem(items: List<String>, token: String): Option<String> {
  return match items {
    [] => None,
    [item, ...rest] => if (string.toLowerCase(of: string.trim(of: item)) == token) {
      produce Some(item)
    } else {
      produce findListItem(items: rest, token: token)
    },
  }
}

// ---------------------------------------------------------------------------
// permessage-deflate negotiation (RFC 7692 §7.1)

type WindowBits =
  | WindowAbsent
  | WindowUnvalued
  | Window(bits: Int)

type DeflateTerms = DeflateTerms(
  serverNoContextTakeover: Bool,
  clientNoContextTakeover: Bool,
  serverWindow: WindowBits,
  clientWindow: WindowBits,
)

let deflateExtension: String = "permessage-deflate"
let noContextTakeover: String =
  "permessage-deflate; server_no_context_takeover; client_no_context_takeover"

/// Pick the first acceptable permessage-deflate offer in a
/// `Sec-WebSocket-Extensions` request header and return the response header
/// value, or `None` to decline. Both directions always drop their context
/// between messages. An offer with unknown, repeated or malformed parameters is
/// skipped, as is one that limits the server's window below 15 bits, which this
/// implementation's compressor cannot honor.
export function negotiatePerMessageDeflate(offers: String): Option<String> {
  return firstAcceptableOffer(offers: string.split(of: offers, separator: ","))
}

function firstAcceptableOffer(offers: List<String>): Option<String> {
  return match offers {
    [] => None,
    [offer, ...rest] => match parseDeflateTerms(extension: offer) {
      None => firstAcceptableOffer(offers: rest),
      Some(terms) => match terms.serverWindow {
        WindowAbsent => Some(noContextTakeover + clientWindowAnswer(window: terms.clientWindow)),
        Window(15) => Some(noContextTakeover + "; server_max_window_bits=15"
          + clientWindowAnswer(window: terms.clientWindow)),
        _ => firstAcceptableOffer(offers: rest),
      },
    },
  }
}

/// The parameter may only be answered when offered, and never above the limit
/// the client named.
function clientWindowAnswer(window: WindowBits): String {
  return match window {
    WindowAbsent => "",
    WindowUnvalued => "; client_max_window_bits=15",
    Window(bits) => "; client_max_window_bits=" + int.toString(of: bits),
  }
}

/// `None` unless `extension` is permessage-deflate with valid parameters.
function parseDeflateTerms(extension: String): Option<DeflateTerms> {
  return match string.split(of: extension, separator: ";") {
    [] => None,
    [name, ...parameters] => if (string.toLowerCase(of: string.trim(of: name)) == deflateExtension) {
      produce parseDeflateParameters(
        parameters: parameters,
        terms: DeflateTerms(
          serverNoContextTakeover: false,
          clientNoContextTakeover: false,
          serverWindow: WindowAbsent,
          clientWindow: WindowAbsent,
        ),
      )
    } else {
      produce None
    },
  }
}

function parseDeflateParameters(
  parameters: List<String>,
  terms: DeflateTerms,
): Option<DeflateTerms> {
  return match parameters {
    [] => Some(terms),
    [parameter, ...rest] => match addDeflateParameter(
      parameter: string.toLowerCase(of: parameter),
      terms: terms,
    ) {
      None => None,
      Some(next) => parseDeflateParameters(parameters: rest, terms: next),
    },
  }
}

function addDeflateParameter(parameter: String, terms: DeflateTerms): Option<DeflateTerms> {
  let DeflateTerms(
    serverNoContextTakeover,
    clientNoContextTakeover,
    serverWindow,
    clientWindow,
  ) = terms
  return match string.split(of: parameter, separator: "=") {
    [name] => match string.trim(of: name) {
      "server_no_context_takeover" => if (serverNoContextTakeover) {
        produce None
      } else {
        produce Some(DeflateTerms(
serverNoContextTakeover: true,
clientNoContextTakeover: clientNoContextTakeover,
serverWindow: serverWindow,
clientWindow: clientWindow,
))
      },
      "client_no_context_takeover" => if (clientNoContextTakeover) {
        produce None
      } else {
        produce Some(DeflateTerms(
serverNoContextTakeover: serverNoContextTakeover,
clientNoContextTakeover: true,
serverWindow: serverWindow,
clientWindow: clientWindow,
))
      },
      "client_max_window_bits" => if (clientWindow == WindowAbsent) {
        produce Some(DeflateTerms(
serverNoContextTakeover: serverNoContextTakeover,
clientNoContextTakeover: clientNoContextTakeover,
serverWindow: serverWindow,
clientWindow: WindowUnvalued,
))
      } else {
        produce None
      },
      _ => None,
    },
    [name, value] => match parseWindowBits(value: string.trim(of: value)) {
      None => None,
      Some(bits) => match string.trim(of: name) {
        "server_max_window_bits" => if (serverWindow == WindowAbsent) {
          produce Some(DeflateTerms(
serverNoContextTakeover: serverNoContextTakeover,
clientNoContextTakeover: clientNoContextTakeover,
serverWindow: Window(bits: bits),
clientWindow: clientWindow,
))
        } else {
          produce None
        },
        "client_max_window_bits" => if (clientWindow == WindowAbsent) {
          produce Some(DeflateTerms(
serverNoContextTakeover: serverNoContextTakeover,
clientNoContextTakeover: clientNoContextTakeover,
serverWindow: serverWindow,
clientWindow: Window(bits: bits),
))
        } else {
          produce None
        },
        _ => None,
      },
    },
    _ => None,
  }
}

/// A window size as a token or quoted string, without leading zeros.
function parseWindowBits(value: String): Option<Int> {
  return match value {
    "8" | "\"8\"" => Some(8),
    "9" | "\"9\"" => Some(9),
    "10" | "\"10\"" => Some(10),
    "11" | "\"11\"" => Some(11),
    "12" | "\"12\"" => Some(12),
    "13" | "\"13\"" => Some(13),
    "14" | "\"14\"" => Some(14),
    "15" | "\"15\"" => Some(15),
    _ => None,
  }
}

// ---------------------------------------------------------------------------
// Client handshake

/// `host` is the Host header value (with any non-default port) and `target`
/// the origin-form path and query. `headers` adds end-to-end headers such as
/// Authorization, Cookie or Origin.
export type ClientRequest = ClientRequest(
  host: String,
  target: String,
  headers: List<Header>,
)

/// `request` is the complete opening handshake to send. Pass the value to
/// `readUpgradeResponse` with the bytes the server answers.
export type ClientHandshake = ClientHandshake(
  request: Bytes,
  private accept: String,
  private offered: Compression,
)

export type UpgradeResponseError =
  /// The server answered with a status other than 101.
  | UpgradeDeclined(status: Int)
  | InvalidUpgradeResponse(message: String)

export type UpgradeResponse =
  | UpgradeResponseIncomplete
  /// `rest` holds frame bytes that followed the response head.
  | UpgradeAccepted(compression: Compression, rest: Bytes)
  | UpgradeResponseRejected(error: UpgradeResponseError)

/// Build a client's opening handshake. `key` is 16 fresh random bytes.
export function clientUpgradeRequest(
  request: ClientRequest,
  compression: Compression,
  key: Bytes,
): Result<ClientHandshake, UpgradeError> {
  let ClientRequest(host, target, headers) = request
  if (host == "" || firstUnsafeOctet(encoded: bytes.fromUtf8(of: host), at: 0) != None
    || firstUnsafeOctet(encoded: bytes.fromUtf8(of: target), at: 0) != None
    || string.slice(of: target, from: 0, to: 1) != "/"
    || string.contains(of: target, substring: "#")) {
    return Err(InvalidUpgrade(message: "WebSocket host or request target is invalid"))
  }
  try rejectHandshakeHeaders(headers: headers, names: [
    "sec-websocket-key",
    "sec-websocket-version",
    "sec-websocket-extensions",
    "sec-websocket-protocol",
  ])
  let extra = match http.formatOriginRequestHeaders(headers: headers) {
    Err(error) => Err(InvalidUpgrade(message: error.message)),
    Ok(lines) => Ok(string.replaceAll(of: lines, target: "\n", with: crlf)),
  }
  let extraLines = try extra
  let encodedKey = crypto.encodeBase64(of: key)
  let accept = try computeAcceptKey(clientKey: encodedKey)
  let extension = match compression {
    NoCompression => "",
    PerMessageDeflate => "Sec-WebSocket-Extensions: " + noContextTakeover + crlf,
  }
  return Ok(ClientHandshake(
    request: bytes.fromUtf8(
      of: "GET " + target + " HTTP/1.1" + crlf +
        "Host: " + host + crlf +
        "Upgrade: websocket" + crlf +
        "Connection: Upgrade" + crlf +
        "Sec-WebSocket-Version: 13" + crlf +
        "Sec-WebSocket-Key: " + encodedKey + crlf +
        extension + extraLines + crlf,
    ),
    accept: accept,
    offered: compression,
  ))
}

/// Check the server's answer. `buffer` is everything received so far; call
/// again with more bytes after `UpgradeResponseIncomplete`.
export function readUpgradeResponse(handshake: ClientHandshake, buffer: Bytes): UpgradeResponse {
  let length = bytes.length(of: buffer)
  return match bytes.indexOf(
    in: bytes.slice(of: buffer, from: 0, to: http.maximumHeaderBytes),
    needle: bytes.fromUtf8(of: crlf + crlf),
    from: 0,
  ) {
    None => if (length >= http.maximumHeaderBytes) {
      produce invalidResponse(message: "WebSocket upgrade response head exceeds 8192 bytes")
    } else {
      produce UpgradeResponseIncomplete
    },
    Some(headEnd) => match readStatus(buffer: buffer) {
      Err(error) => UpgradeResponseRejected(error: error),
      Ok(headersAt) => match checkUpgradeHeaders(
        handshake: handshake,
        lines: bytes.slice(of: buffer, from: headersAt, to: sum(left: headEnd, right: 4)),
      ) {
        Err(error) => UpgradeResponseRejected(error: error),
        Ok(compression) => UpgradeAccepted(
          compression: compression,
          rest: bytes.slice(of: buffer, from: sum(left: headEnd, right: 4), to: length),
        ),
      },
    },
  }
}

function invalidResponse(message: String): UpgradeResponse {
  return UpgradeResponseRejected(error: InvalidUpgradeResponse(message: message))
}

/// Offset of the first header line of an HTTP/1.1 101 response.
function readStatus(buffer: Bytes): Result<Int, UpgradeResponseError> {
  let malformed = InvalidUpgradeResponse(message: "WebSocket upgrade response has a malformed status line")
  let lineEnd = match bytes.indexOf(in: buffer, needle: bytes.fromUtf8(of: crlf), from: 0) {
    None => 0,
    Some(at) => at,
  }
  let line = bytes.slice(of: buffer, from: 0, to: lineEnd)
  // A bare CR or LF here could hide a header line from this parser that a more
  // lenient one in between would honor.
  if (firstControlOctet(encoded: line, at: 0) != None) {
    return Err(malformed)
  }
  // The reason phrase may hold octets that are not UTF-8, so only the version,
  // the status and the space after it are decoded.
  let start = match bytes.toUtf8(of: bytes.slice(of: line, from: 0, to: 13)) {
    None => "",
    Some(text) => text,
  }
  let version = string.slice(of: start, from: 0, to: 9)
  let separator = string.slice(of: start, from: 12, to: 13)
  if ((version != "HTTP/1.1 " && version != "HTTP/1.0 ")
    || (separator != " " && separator != "")) {
    return Err(malformed)
  }
  return match int.fromString(of: string.slice(of: start, from: 9, to: 12)) {
    Err(_) => Err(malformed),
    Ok(101) => if (version == "HTTP/1.1 ") {
      produce Ok(sum(left: lineEnd, right: 2))
    } else {
      produce Err(malformed)
    },
    Ok(status) => if (status >= 100 && status <= 999) {
      produce Err(UpgradeDeclined(status: status))
    } else {
      produce Err(malformed)
    },
  }
}

/// Offset of the first control octet other than HTAB (RFC 9112 §4 allows HTAB,
/// SP, visible ASCII and obs-text in a reason phrase).
function firstControlOctet(encoded: Bytes, at: Int): Option<Int> {
  return match bytes.readU8(of: encoded, at: at) {
    Err(_) => None,
    Ok(octet) => if ((octet < 32 && octet != 9) || octet == 127) {
      produce Some(at)
    } else {
      produce firstControlOctet(encoded: encoded, at: sum(left: at, right: 1))
    },
  }
}

/// RFC 6455 §4.1 response checks. The header lines are parsed by `uno:http`
/// behind a fixed request line, so both directions share one strict parser; a
/// response that declares a body is incomplete there and is rejected.
function checkUpgradeHeaders(
  handshake: ClientHandshake,
  lines: Bytes,
): Result<Compression, UpgradeResponseError> {
  let prefix = bytes.fromUtf8(of: "GET / HTTP/1.1" + crlf + "Host: websocket" + crlf)
  let parsed = match http.feed(buffer: bytes.concat(left: prefix, right: lines)) {
    RequestReady(request, _) => Ok(request.headers),
    _ => Err(InvalidUpgradeResponse(message: "WebSocket upgrade response has malformed headers")),
  }
  let headers = try parsed
  let upgrade = try responseHeader(headers: headers, name: "upgrade")
  let connection = try responseHeader(headers: headers, name: "connection")
  let accept = try responseHeader(headers: headers, name: "sec-websocket-accept")
  if (string.toLowerCase(of: upgrade) != "websocket"
    || findToken(value: connection, token: "upgrade") == None) {
    return Err(InvalidUpgradeResponse(message: "server did not switch to the WebSocket protocol"))
  }
  if (accept != handshake.accept) {
    return Err(InvalidUpgradeResponse(message: "Sec-WebSocket-Accept does not match the key sent"))
  }
  let protocol = try responseHeader(headers: headers, name: "sec-websocket-protocol")
  if (protocol != "") {
    return Err(InvalidUpgradeResponse(message: "server selected a subprotocol that was not offered"))
  }
  let extension = try responseHeader(headers: headers, name: "sec-websocket-extensions")
  if (extension == "") {
    return Ok(NoCompression)
  }
  // The server must confirm that it drops its context between messages, and
  // may not limit a client window that was not offered.
  return match parseDeflateTerms(extension: extension) {
    Some(terms) => if (handshake.offered == PerMessageDeflate && terms.serverNoContextTakeover
      && terms.clientWindow == WindowAbsent) {
      produce Ok(PerMessageDeflate)
    } else {
      produce Err(InvalidUpgradeResponse(message: "server chose extension terms that were not offered"))
    },
    None => Err(InvalidUpgradeResponse(message: "server chose an extension that was not offered")),
  }
}

/// An absent header reads as "", which no caller accepts as a real value.
function responseHeader(
  headers: List<Header>,
  name: String,
): Result<String, UpgradeResponseError> {
  return match http.getSingleHeader(headers: headers, name: name) {
    Ok(Some(value)) => Ok(value),
    Ok(None) => Ok(""),
    Err(error) => Err(InvalidUpgradeResponse(message: error.message)),
  }
}

function rejectHandshakeHeaders(
  headers: List<Header>,
  names: List<String>,
): Result<void, UpgradeError> {
  return match names {
    [] => Ok(void),
    [name, ...rest] => match http.getHeader(headers: headers, name: name) {
      Some(_) => Err(InvalidUpgrade(message: "WebSocket handshake owns request header: " + name)),
      None => rejectHandshakeHeaders(headers: headers, names: rest),
    },
  }
}

/// Offset of the first octet that is not visible ASCII and so could end the
/// request line or the Host header early.
function firstUnsafeOctet(encoded: Bytes, at: Int): Option<Int> {
  return match bytes.readU8(of: encoded, at: at) {
    Err(_) => None,
    Ok(octet) => if (octet <= 32 || octet >= 127) {
      produce Some(at)
    } else {
      produce firstUnsafeOctet(encoded: encoded, at: sum(left: at, right: 1))
    },
  }
}

let crlf: String = "\u{D}\n"

// ---------------------------------------------------------------------------
// Byte and integer access whose bounds the callers have established

function byteAt(of: Bytes, at: Int): Int {
  return match bytes.readU8(of: of, at: at) {
    Ok(value) => value,
    Err(_) => panic("WebSocket byte index invariant"),
  }
}

function shortAt(of: Bytes, at: Int): Int {
  return sum(
    left: product(left: byteAt(of: of, at: at), right: 256),
    right: byteAt(of: of, at: sum(left: at, right: 1)),
  )
}

function wordAt(of: Bytes, at: Int): U32 {
  return narrow(of: sum(
    left: product(left: shortAt(of: of, at: at), right: 65536),
    right: shortAt(of: of, at: sum(left: at, right: 2)),
  ))
}

function narrow(of: Int): U32 {
  return match u32.fromInt(of: of) {
    Ok(value) => value,
    Err(_) => panic("WebSocket 32-bit word invariant"),
  }
}

function sum(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("WebSocket integer addition invariant"),
  }
}

function difference(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("WebSocket integer subtraction invariant"),
  }
}

function product(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("WebSocket integer multiplication invariant"),
  }
}
