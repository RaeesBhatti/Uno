// posix:websocket — stateful RFC 6455 endpoints with RFC 7692
// permessage-deflate, for `posix:http_server` connections and outbound clients.
//
// `=WsCodec` is the whole protocol state of one connection and performs no I/O:
// feed it received bytes with `receive`, take events with `next` until
// `WsNeedsInput`, queue traffic with `send`, and write what `takeOutput`
// returns. It answers pings, echoes Close, and queues the right Close frame
// when the peer violates the protocol.
//
// Server, one `http_server` event loop:
//   HttpRequest          -> `upgrade`
//   RawData              -> `receive`, then `next` until `WsNeedsInput`, `flush`
//   RawWriteCompleted    -> `writeCompleted`, `flush`
//   ClientClosed         -> `discard`
//
// Client: `connectPlain` or `connectSecure` over a connected stream, then
// `clientSend` and `clientNext`. A client that shares a reactor uses
// `beginClient` and `finishClient` and moves the bytes itself.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import { type Request } from "uno:http"
import "uno:list" as list
import "uno:string" as string
import "uno:websocket_frame" as frames
import {
  type ClientHandshake,
  type ClientRequest,
  type CloseStatus,
  type Compression,
  type Frame,
  type =FrameDecoder,
  type FrameError,
  type MaskKey,
  type MessageKind,
  type Peer,
  type UpgradeError,
  type UpgradeResponseError,
  BinaryKind,
  BinaryMessage,
  ClientPeer,
  CloseFrame,
  CloseReceived,
  CompressedMessage,
  DecodeFailed,
  DecoderNeedsInput,
  FrameDecoded,
  FrameError,
  InvalidPayload,
  Masked,
  MessageFrame,
  MessageTooBig,
  NoCompression,
  PerMessageDeflate,
  PingFrame,
  PingReceived,
  PongFrame,
  PongReceived,
  ServerPeer,
  TextKind,
  TextMessage,
  Unmasked,
  UpgradeAccepted,
  UpgradeResponseIncomplete,
  UpgradeResponseRejected,
} from "uno:websocket_frame"
import "posix:gzip" as gzip
import {
  type =GzipDecompressor,
  type GzipLevel,
  CompressedChunk,
  CompressFailed,
  DecompressedChunk,
  DecompressFailed,
  RawDeflate,
} from "posix:gzip"
import "posix:http_server" as httpServer
import { type =Server, type ServerError, ActionAccepted, ActionRejected } from "posix:http_server"
import "posix:net" as net
import { type Connection } from "posix:net"
import "posix:socket" as tcp
import {
  type =Socket,
  SocketData,
  SocketEnd,
  SocketReadFailed,
  SocketWriteFailed,
  SocketWritten,
} from "posix:socket"
import { type SystemError } from "posix:system"
import "posix:tls" as tls
import {
  type TlsError,
  type =TlsStream,
  TlsData,
  TlsEnd,
  TlsReadFailed,
  TlsWriteFailed,
  TlsWritten,
} from "posix:tls"

export type WsError =
  | InvalidConfiguration(message: String)
  /// The peer broke RFC 6455 or RFC 7692, or exceeded `maxPayloadBytes`; or an
  /// outbound frame would have.
  | ProtocolFailure(error: FrameError)
  /// A Close frame was already sent or the connection has finished.
  | NotOpen
  | CompressionFailed(message: String)
  | EntropyUnavailable(message: String)
  | UpgradeRejected(error: UpgradeError)
  | UpgradeResponseFailed(error: UpgradeResponseError)
  | ServerActionFailed(error: ServerError)
  | SocketFailed(error: SystemError)
  | TlsFailed(error: TlsError)
  /// The transport ended without a WebSocket Close frame (status 1006).
  | ConnectionLost

/// Whether to negotiate permessage-deflate, and which outbound messages to
/// deflate once negotiated: those of at least `thresholdBytes`.
export type CompressionPolicy =
  | CompressionDisabled
  | CompressAbove(thresholdBytes: Int, level: GzipLevel)

export type WsConfig = WsConfig(
  private maxPayloadBytes: Int,
  private policy: CompressionPolicy,
)

export type Message =
  | Text(text: String)
  | Binary(payload: Bytes)

export type Outbound =
  | SendMessage(message: Message)
  /// At most 125 payload bytes, returned in the peer's pong.
  | SendPing(payload: Bytes)
  /// Start the closing handshake. Nothing more can be sent; keep receiving
  /// until the peer's Close arrives, under a deadline of the caller's.
  | SendClose(status: Option<CloseStatus>)

export type WsEvent =
  | MessageReceived(message: Message)
  /// The pong is already queued, unless our own Close was sent first.
  | Pinged(payload: Bytes)
  | Ponged(payload: Bytes)

/// Protocol state of one connection, server or client.
export type =WsCodec = WsCodec(
  private phase: =Phase,
  private link: Link,
  private output: Output,
)

export type =WsStep =
  | WsNeedsInput(codec: =WsCodec)
  | WsReceived(codec: =WsCodec, event: WsEvent)
  /// The peer's Close arrived and the closing handshake is complete once the
  /// queued output is written. No more events follow.
  | WsPeerClosed(codec: =WsCodec, status: Option<CloseStatus>)
  /// The connection failed. A Close frame naming the reason is queued; write
  /// it, then close the transport. No more events follow.
  | WsFailed(codec: =WsCodec, error: WsError)

export type =SendStep =
  | WsQueued(codec: =WsCodec)
  | WsSendRejected(codec: =WsCodec, error: WsError)

export type =OutputStep = WsOutput(codec: =WsCodec, contents: Bytes)

export type =MeasuredOutput = MeasuredOutput(codec: =WsCodec, queuedBytes: Int)

type =Phase =
  | Active(decoder: =FrameDecoder, sending: Sending)
  | Finished

type Sending = | MaySend | CloseSent

type Link = Link(config: WsConfig, peer: Peer, compression: Compression)

/// `queued` is newest first. Only the latest unanswered ping needs a pong (RFC
/// 6455 §5.5.3), so a ping flood cannot grow the queue. `transport` tracks the
/// single write `http_server` allows a raw connection.
type Output = Output(
  queued: List<Bytes>,
  queuedBytes: Int,
  pong: Bytes,
  transport: TransportState,
)

type TransportState = | WriteIdle | WriteInFlight

// ---------------------------------------------------------------------------
// Configuration

/// `maxPayloadBytes` (1 through 64 MiB) bounds each received message, both as
/// sent and after inflation.
export function config(
  maxPayloadBytes: Int,
  policy: CompressionPolicy,
): Result<WsConfig, WsError> {
  if (maxPayloadBytes < 1 || maxPayloadBytes > frames.maximumPayloadBytes) {
    return Err(InvalidConfiguration(
      message: "WebSocket maxPayloadBytes must be between 1 and 67108864",
    ))
  }
  return match policy {
    CompressAbove(thresholdBytes, _) if thresholdBytes < 0 => Err(InvalidConfiguration(
      message: "WebSocket compression thresholdBytes must not be negative",
    )),
    _ => Ok(WsConfig(maxPayloadBytes: maxPayloadBytes, policy: policy)),
  }
}

/// 64 MiB messages, and fastest-level deflate from 512 bytes when negotiated.
export function defaultConfig(): Result<WsConfig, WsError> {
  return match gzip.level(value: 1) {
    Err(error) => Err(CompressionFailed(message: error.message)),
    Ok(level) => config(
      maxPayloadBytes: frames.maximumPayloadBytes,
      policy: CompressAbove(thresholdBytes: 512, level: level),
    ),
  }
}

function offeredCompression(config: WsConfig): Compression {
  return match config.policy {
    CompressionDisabled => NoCompression,
    CompressAbove(_, _) => PerMessageDeflate,
  }
}

// ---------------------------------------------------------------------------
// Codec

/// The codec for a server whose 101 response negotiated `compression`.
/// `upgrade` does this for `posix:http_server`.
export function startServer(config: WsConfig, compression: Compression): =WsCodec {
  return startCodec(link: Link(config: config, peer: ClientPeer, compression: compression))
}

function startCodec(link: Link): =WsCodec {
  let decoderConfig = match frames.decoderConfig(
    peer: link.peer,
    compression: link.compression,
    maxPayloadBytes: link.config.maxPayloadBytes,
  ) {
    Ok(value) => value,
    Err(_) => panic("WebSocket payload limit invariant"),
  }
  return WsCodec(
    phase: Active(decoder: frames.startDecoder(config: decoderConfig), sending: MaySend),
    link: link,
    output: Output(queued: [], queuedBytes: 0, pong: bytes.empty, transport: WriteIdle),
  )
}

/// Release a codec whose connection is gone.
export function discard(codec: =WsCodec): void {
  let WsCodec(=phase, _, _) = codec
  return match phase {
    Finished => void,
    Active(=decoder, _) => frames.discardDecoder(decoder: decoder),
  }
}

/// Add bytes read from the peer. Drain `next` before receiving more. On an
/// `http_server` connection this also marks the previous write complete, since
/// raw data is only delivered between writes.
export function receive(codec: =WsCodec, chunk: Bytes): =WsCodec {
  let WsCodec(=phase, link, output) = codec
  return WsCodec(
    phase: match phase {
      Finished => Finished,
      Active(=decoder, sending) => Active(
        decoder: frames.receive(decoder: decoder, chunk: chunk),
        sending: sending,
      ),
    },
    link: link,
    output: withTransport(output: output, transport: WriteIdle),
  )
}

/// Take the next event from the received bytes.
export function next(codec: =WsCodec): =WsStep {
  let WsCodec(=phase, link, output) = codec
  return match phase {
    Finished => WsNeedsInput(codec: WsCodec(phase: Finished, link: link, output: output)),
    Active(=decoder, sending) => match frames.decode(decoder: decoder) {
      DecoderNeedsInput(=waiting) => WsNeedsInput(codec: WsCodec(
        phase: Active(decoder: waiting, sending: sending),
        link: link,
        output: output,
      )),
      DecodeFailed(error) => failed(link: link, sending: sending, output: output, error: error),
      FrameDecoded(=ready, event) => match event {
        TextMessage(text) => WsReceived(
          codec: WsCodec(
            phase: Active(decoder: ready, sending: sending),
            link: link,
            output: output,
          ),
          event: MessageReceived(message: Text(text: text)),
        ),
        BinaryMessage(payload) => WsReceived(
          codec: WsCodec(
            phase: Active(decoder: ready, sending: sending),
            link: link,
            output: output,
          ),
          event: MessageReceived(message: Binary(payload: payload)),
        ),
        CompressedMessage(kind, payload) => match inflateMessage(
          kind: kind,
          payload: payload,
          maxPayloadBytes: link.config.maxPayloadBytes,
        ) {
          Err(error) => {
            frames.discardDecoder(decoder: ready)
            produce failed(link: link, sending: sending, output: output, error: error)
          },
          Ok(message) => WsReceived(
            codec: WsCodec(
              phase: Active(decoder: ready, sending: sending),
              link: link,
              output: output,
            ),
            event: MessageReceived(message: message),
          ),
        },
        PongReceived(payload) => WsReceived(
          codec: WsCodec(
            phase: Active(decoder: ready, sending: sending),
            link: link,
            output: output,
          ),
          event: Ponged(payload: payload),
        ),
        PingReceived(payload) => match sending {
          // Nothing may follow our own Close frame.
          CloseSent => WsReceived(
            codec: WsCodec(
              phase: Active(decoder: ready, sending: CloseSent),
              link: link,
              output: output,
            ),
            event: Pinged(payload: payload),
          ),
          MaySend => match encode(link: link, frame: PongFrame(payload: payload)) {
            Err(error) => {
              frames.discardDecoder(decoder: ready)
              produce WsFailed(
                codec: WsCodec(phase: Finished, link: link, output: output),
                error: error,
              )
            },
            Ok(pong) => WsReceived(
              codec: WsCodec(
                phase: Active(decoder: ready, sending: MaySend),
                link: link,
                output: Output(
                  queued: output.queued,
                  queuedBytes: output.queuedBytes,
                  pong: pong,
                  transport: output.transport,
                ),
              ),
              event: Pinged(payload: payload),
            ),
          },
        },
        CloseReceived(status) => {
          frames.discardDecoder(decoder: ready)
          produce WsPeerClosed(
            codec: WsCodec(
              phase: Finished,
              link: link,
              output: withFinalClose(
                link: link,
                sending: sending,
                output: output,
                status: status,
              ),
            ),
            status: status,
          )
        },
      },
    },
  }
}

function failed(link: Link, sending: Sending, output: Output, error: FrameError): =WsStep {
  return WsFailed(
    codec: WsCodec(
      phase: Finished,
      link: link,
      output: withFinalClose(
        link: link,
        sending: sending,
        output: output,
        status: Some(frames.failureStatus(error: error)),
      ),
    ),
    error: ProtocolFailure(error: error),
  )
}

/// Queue our Close unless one was already sent. A client without entropy to
/// mask it closes the transport without one, which the peer reports as 1006.
function withFinalClose(
  link: Link,
  sending: Sending,
  output: Output,
  status: Option<CloseStatus>,
): Output {
  return match sending {
    CloseSent => output,
    MaySend => match encode(link: link, frame: CloseFrame(status: status)) {
      Ok(wire) => enqueue(output: output, wire: wire),
      Err(_) => output,
    },
  }
}

/// Queue one message or control frame.
export function send(codec: =WsCodec, outbound: Outbound): =SendStep {
  let WsCodec(=phase, link, output) = codec
  return match phase {
    Finished => WsSendRejected(
      codec: WsCodec(phase: Finished, link: link, output: output),
      error: NotOpen,
    ),
    Active(=decoder, sending) => {
      let encoded = match sending {
        CloseSent => Err(NotOpen),
        MaySend => match outbound {
          SendMessage(message) => encodeMessage(link: link, message: message),
          SendPing(payload) => encode(link: link, frame: PingFrame(payload: payload)),
          SendClose(status) => encode(link: link, frame: CloseFrame(status: status)),
        },
      }
      produce match encoded {
        Err(error) => WsSendRejected(
          codec: WsCodec(
            phase: Active(decoder: decoder, sending: sending),
            link: link,
            output: output,
          ),
          error: error,
        ),
        Ok(wire) => WsQueued(codec: WsCodec(
          phase: Active(
            decoder: decoder,
            sending: match outbound {
              SendClose(_) => CloseSent,
              _ => sending,
            },
          ),
          link: link,
          output: enqueue(output: output, wire: wire),
        )),
      }
    },
  }
}

/// Take everything queued, to be written to the peer in order.
export function takeOutput(codec: =WsCodec): =OutputStep {
  let WsCodec(=phase, link, output) = codec
  let Output(queued, _, pong, transport) = output
  // The pong goes first: a queued Close must stay the last frame.
  return WsOutput(
    codec: WsCodec(
      phase: phase,
      link: link,
      output: Output(queued: [], queuedBytes: 0, pong: bytes.empty, transport: transport),
    ),
    contents: bytes.concatAll(chunks: list.prepend(item: pong, onto: list.reverse(of: queued))),
  )
}

/// Bytes queued by `send` and not yet taken, for producers that must pause
/// while a slow peer catches up.
export function measureOutput(codec: =WsCodec): =MeasuredOutput {
  let WsCodec(=phase, link, output) = codec
  return MeasuredOutput(
    codec: WsCodec(phase: phase, link: link, output: output),
    queuedBytes: output.queuedBytes,
  )
}

function enqueue(output: Output, wire: Bytes): Output {
  return Output(
    queued: list.prepend(item: wire, onto: output.queued),
    queuedBytes: sum(left: output.queuedBytes, right: bytes.length(of: wire)),
    pong: output.pong,
    transport: output.transport,
  )
}

function withTransport(output: Output, transport: TransportState): Output {
  return Output(
    queued: output.queued,
    queuedBytes: output.queuedBytes,
    pong: output.pong,
    transport: transport,
  )
}

function encodeMessage(link: Link, message: Message): Result<Bytes, WsError> {
  let kind = match message | Text(_) => TextKind | Binary(_) => BinaryKind
  let payload = match message {
    Text(text) => bytes.fromUtf8(of: text),
    Binary(value) => value,
  }
  let plain = MessageFrame(kind: kind, compressed: false, final: true, payload: payload)
  let length = bytes.length(of: payload)
  let chosen = match deflateLevel(link: link, length: length) {
    None => plain,
    Some(level) => {
      let deflated = try deflatePayload(payload: payload, level: level)
      // Incompressible data would grow; any message may be sent uncompressed.
      produce if (bytes.length(of: deflated) < length) {
        produce MessageFrame(kind: kind, compressed: true, final: true, payload: deflated)
      } else {
        produce plain
      }
    },
  }
  return encode(link: link, frame: chosen)
}

/// The level to deflate a `length`-byte message at, or `None` to send it plain.
function deflateLevel(link: Link, length: Int): Option<GzipLevel> {
  return match link.compression {
    NoCompression => None,
    PerMessageDeflate => match link.config.policy {
      CompressionDisabled => None,
      CompressAbove(thresholdBytes, level) => if (length >= thresholdBytes) {
        produce Some(level)
      } else {
        produce None
      },
    },
  }
}

function encode(link: Link, frame: Frame): Result<Bytes, WsError> {
  let masking = match link.peer {
    ClientPeer => Ok(Unmasked),
    ServerPeer => match randomMaskKey() {
      Ok(key) => Ok(Masked(key: key)),
      Err(error) => Err(error),
    },
  }
  let chosen = try masking
  return protocolResult(of: frames.encodeFrame(frame: frame, masking: chosen))
}

function randomMaskKey(): Result<MaskKey, WsError> {
  let random = try randomBytes(count: 4)
  return protocolResult(of: frames.maskKey(of: random))
}

function randomBytes(count: Int): Result<Bytes, WsError> {
  return match crypto.randomBytes(count: count) {
    Ok(value) => Ok(value),
    Err(error) => Err(EntropyUnavailable(message: error.message)),
  }
}

function protocolResult<T>(of: Result<T, FrameError>): Result<T, WsError> {
  return match of {
    Ok(value) => Ok(value),
    Err(error) => Err(ProtocolFailure(error: error)),
  }
}

// ---------------------------------------------------------------------------
// permessage-deflate payloads (RFC 7692 §7.2)

/// Deflate, sync-flush and strip the flush marker. Ending the stream with a
/// BFINAL block instead (RFC 7692 §7.2.3.4) is legal but loses data: some peers
/// stop inflating after the first one.
function deflatePayload(payload: Bytes, level: GzipLevel): Result<Bytes, WsError> {
  return match gzip.startCompressFormat(level: level, format: RawDeflate) {
    Err(error) => Err(CompressionFailed(message: error.message)),
    Ok(=compressor) => match gzip.pushCompress(compressor: compressor, chunk: payload) {
      CompressFailed(error) => Err(CompressionFailed(message: error.message)),
      CompressedChunk(=pushed, head) => match gzip.flushCompress(compressor: pushed) {
        CompressFailed(error) => Err(CompressionFailed(message: error.message)),
        CompressedChunk(=flushed, tail) => {
          gzip.abortCompress(compressor: flushed)
          let stream = bytes.concat(left: head, right: tail)
          produce Ok(bytes.slice(
            of: stream,
            from: 0,
            to: match bytes.length(of: stream) - 4 | Ok(end) => end | Err(_) => 0,
          ))
        },
      },
    },
  }
}

function inflateMessage(
  kind: MessageKind,
  payload: Bytes,
  maxPayloadBytes: Int,
): Result<Message, FrameError> {
  let inflated = try inflatePayload(payload: payload, maxPayloadBytes: maxPayloadBytes)
  return match kind {
    BinaryKind => Ok(Binary(payload: inflated)),
    TextKind => match frames.textFromPayload(payload: inflated) {
      Ok(text) => Ok(Text(text: text)),
      Err(error) => Err(error),
    },
  }
}

/// Where an inflater may find that the previous piece completed the stream.
type StreamPiece =
  | MustContinue(chunk: Bytes)
  | MayHaveEnded(chunk: Bytes)

/// Restore the stripped `00 00 ff ff` and inflate in one bounded pass. Senders
/// usually leave the stream open, so an empty final block (`03 00`) closes it.
/// RFC 7692 also lets a sender set BFINAL. The stream is then already complete
/// at one of three points: before a last octet of `00` that opens the stripped
/// block, at the end of the payload, or after the restored octets. The inflater
/// rejects input after the end of a stream, so each point starts a new piece;
/// a stream that ends anywhere else has trailing data and is invalid.
function inflatePayload(payload: Bytes, maxPayloadBytes: Int): Result<Bytes, FrameError> {
  let length = bytes.length(of: payload)
  let lastAt = match length - 1 | Ok(value) => value | Err(_) => 0
  let last = bytes.slice(of: payload, from: lastAt, to: length)
  let zero = bytes.fromIntList(of: [0])
  return match gzip.startDecompressFormat(
    format: RawDeflate,
    maximumOutputBytes: maxPayloadBytes,
  ) {
    Err(error) => Err(inflateFailure(message: error.message)),
    Ok(=decompressor) => inflatePieces(
      decompressor: decompressor,
      pieces: [
        MustContinue(chunk: bytes.slice(of: payload, from: 0, to: lastAt)),
        if (last == zero) {
          produce MayHaveEnded(chunk: last)
        } else {
          produce MustContinue(chunk: last)
        },
        MayHaveEnded(chunk: zero),
        MustContinue(chunk: bytes.fromIntList(of: [0, 255, 255])),
        MayHaveEnded(chunk: bytes.fromIntList(of: [3])),
        MustContinue(chunk: zero),
      ],
      inflated: [],
    ),
  }
}

/// `inflated` is newest first.
function inflatePieces(
  decompressor: =GzipDecompressor,
  pieces: List<StreamPiece>,
  inflated: List<Bytes>,
): Result<Bytes, FrameError> {
  return match pieces {
    [] => match gzip.finishDecompress(decompressor: decompressor) {
      Ok(output) => Ok(bytes.concatAll(
        chunks: list.reverse(of: list.prepend(item: output, onto: inflated)),
      )),
      Err(error) => Err(inflateFailure(message: error.message)),
    },
    [piece, ...rest] => match gzip.pushDecompress(
      decompressor: decompressor,
      chunk: match piece | MustContinue(chunk) => chunk | MayHaveEnded(chunk) => chunk,
    ) {
      DecompressedChunk(=next, output) => inflatePieces(
        decompressor: next,
        pieces: rest,
        inflated: list.prepend(item: output, onto: inflated),
      ),
      // `MayHaveEnded` pieces are one octet, so trailing data there means that
      // the stream was complete before the piece.
      DecompressFailed(error) => match piece {
        MayHaveEnded(_) if string.contains(of: error.message, substring: "trailing data") => Ok(
          bytes.concatAll(chunks: list.reverse(of: inflated)),
        ),
        _ => Err(inflateFailure(message: error.message)),
      },
    },
  }
}

/// `posix:gzip` reports its output bound only in the message. The text selects
/// close code 1009 over 1007; the bound holds either way.
function inflateFailure(message: String): FrameError {
  return FrameError(
    violation: if (string.contains(of: message, substring: "exceeded maximumOutputBytes")) {
      produce MessageTooBig
    } else {
      produce InvalidPayload
    },
    message: "WebSocket compressed message: " + message,
  )
}

// ---------------------------------------------------------------------------
// posix:http_server connections

export type =UpgradeStep =
  | WsUpgraded(server: =Server, codec: =WsCodec)
  /// The request still awaits a response; for `UpgradeRejected` that is
  /// `websocket_frame.upgradeRefusal`.
  | WsUpgradeRejected(server: =Server, error: WsError)

export type =FlushStep =
  | WsFlushed(server: =Server, codec: =WsCodec)
  /// The connection finished, its last bytes were written, and it is closed.
  | WsDisconnected(server: =Server)
  /// The output is still queued.
  | WsFlushFailed(server: =Server, codec: =WsCodec, error: WsError)

/// Answer an `HttpRequest` with 101 and take over the connection. The first
/// `flush` that can write follows the `RawWriteCompleted` or `RawData` event
/// ending that response. Check `Origin` and authentication before calling.
export function upgrade(
  server: =Server,
  connection: Connection,
  request: Request,
  config: WsConfig,
  date: String,
): =UpgradeStep {
  return match frames.serverUpgradeResponse(
    request: request,
    compression: offeredCompression(config: config),
  ) {
    Err(error) => WsUpgradeRejected(server: server, error: UpgradeRejected(error: error)),
    Ok(response) => match httpServer.switchProtocol(
      server: server,
      connection: connection,
      headers: response.headers,
      date: date,
    ) {
      ActionRejected(=unchanged, error) => WsUpgradeRejected(
        server: unchanged,
        error: ServerActionFailed(error: error),
      ),
      ActionAccepted(=switched) => {
        let WsCodec(=phase, link, output) = startServer(
          config: config,
          compression: response.compression,
        )
        produce WsUpgraded(
          server: switched,
          codec: WsCodec(
            phase: phase,
            link: link,
            output: withTransport(output: output, transport: WriteInFlight),
          ),
        )
      },
    },
  }
}

/// Record `RawWriteCompleted`.
export function writeCompleted(codec: =WsCodec): =WsCodec {
  let WsCodec(=phase, link, output) = codec
  return WsCodec(
    phase: phase,
    link: link,
    output: withTransport(output: output, transport: WriteIdle),
  )
}

/// Write queued output, or close the connection once it has finished and
/// nothing is left to write. While a write is in flight this does nothing; the
/// output goes with the `flush` after `RawWriteCompleted`.
export function flush(server: =Server, connection: Connection, codec: =WsCodec): =FlushStep {
  let WsCodec(=phase, link, output) = codec
  if (output.transport == WriteInFlight) {
    return WsFlushed(server: server, codec: WsCodec(phase: phase, link: link, output: output))
  }
  let WsOutput(=taken, contents) = takeOutput(
    codec: WsCodec(phase: phase, link: link, output: output),
  )
  if (bytes.length(of: contents) > 0) {
    return match httpServer.writeRaw(server: server, connection: connection, contents: contents) {
      ActionAccepted(=writing) => {
        let WsCodec(=current, _, drained) = taken
        produce WsFlushed(
          server: writing,
          codec: WsCodec(
            phase: current,
            link: link,
            output: withTransport(output: drained, transport: WriteInFlight),
          ),
        )
      },
      ActionRejected(=unchanged, error) => {
        let WsCodec(=current, _, drained) = taken
        produce WsFlushFailed(
          server: unchanged,
          codec: WsCodec(
            phase: current,
            link: link,
            output: enqueue(output: drained, wire: contents),
          ),
          error: ServerActionFailed(error: error),
        )
      },
    }
  }
  let WsCodec(=current, _, drained) = taken
  return match current {
    Active(=decoder, sending) => WsFlushed(
      server: server,
      codec: WsCodec(
        phase: Active(decoder: decoder, sending: sending),
        link: link,
        output: drained,
      ),
    ),
    Finished => match httpServer.closeClient(server: server, connection: connection) {
      ActionAccepted(=closed) => WsDisconnected(server: closed),
      ActionRejected(=unchanged, error) => WsFlushFailed(
        server: unchanged,
        codec: WsCodec(phase: Finished, link: link, output: drained),
        error: ServerActionFailed(error: error),
      ),
    },
  }
}

// ---------------------------------------------------------------------------
// Outbound clients

export type =ClientStart =
  | ClientNeedsInput
  | ClientReady(codec: =WsCodec)
  | ClientRejected(error: WsError)

/// A connected client that owns its transport and blocks on it. A failed or
/// timed-out operation releases the transport.
export type =WsClient = WsClient(private transport: =Transport, private codec: =WsCodec)

export type =ClientSendStep =
  | ClientSent(client: =WsClient)
  /// Nothing was sent and the connection is unaffected.
  | ClientSendRejected(client: =WsClient, error: WsError)
  | ClientSendFailed(error: WsError)

export type =ClientStep =
  | ClientReceived(client: =WsClient, event: WsEvent)
  /// The closing handshake completed and the transport is closed.
  | ClientClosed(status: Option<CloseStatus>)
  | ClientFailed(error: WsError)

type =Transport =
  | PlainTransport(socket: =Socket)
  | SecureTransport(stream: =TlsStream, timeoutMilliseconds: Int)

type =TransportRead =
  | TransportData(transport: =Transport, contents: Bytes)
  | TransportReadFailed(error: WsError)

let readBytes: Int = 65536
let writeBytes: Int = 262144

/// Build an opening handshake with a random key. Send its `request`, then pass
/// everything received to `finishClient`.
export function beginClient(
  request: ClientRequest,
  config: WsConfig,
): Result<ClientHandshake, WsError> {
  let key = try randomBytes(count: 16)
  return match frames.clientUpgradeRequest(
    request: request,
    compression: offeredCompression(config: config),
    key: key,
  ) {
    Ok(handshake) => Ok(handshake),
    Err(error) => Err(UpgradeRejected(error: error)),
  }
}

/// Validate the server's answer. `received` is every byte so far; frames that
/// followed the response are already in the ready codec.
export function finishClient(
  handshake: ClientHandshake,
  config: WsConfig,
  received: Bytes,
): =ClientStart {
  return match frames.readUpgradeResponse(handshake: handshake, buffer: received) {
    UpgradeResponseIncomplete => ClientNeedsInput,
    UpgradeResponseRejected(error) => ClientRejected(error: UpgradeResponseFailed(error: error)),
    UpgradeAccepted(compression, rest) => ClientReady(codec: receive(
      codec: startCodec(link: Link(config: config, peer: ServerPeer, compression: compression)),
      chunk: rest,
    )),
  }
}

/// Open a WebSocket on a connected TCP socket. Each blocking wait uses the
/// socket's own timeout.
export function connectPlain(
  socket: =Socket,
  request: ClientRequest,
  config: WsConfig,
): Result<=WsClient, WsError> {
  return openClient(
    transport: PlainTransport(socket: socket),
    request: request,
    config: config,
  )
}

/// Open a WebSocket on a TLS stream. `timeoutMilliseconds` bounds each read
/// and each write.
export function connectSecure(
  stream: =TlsStream,
  request: ClientRequest,
  config: WsConfig,
  timeoutMilliseconds: Int,
): Result<=WsClient, WsError> {
  return openClient(
    transport: SecureTransport(stream: stream, timeoutMilliseconds: timeoutMilliseconds),
    request: request,
    config: config,
  )
}

function openClient(
  transport: =Transport,
  request: ClientRequest,
  config: WsConfig,
): Result<=WsClient, WsError> {
  return match beginClient(request: request, config: config) {
    Err(error) => {
      closeTransport(transport: transport)
      produce Err(error)
    },
    Ok(handshake) => match writeTransport(
      transport: transport,
      contents: handshake.request,
      offset: 0,
    ) {
      Err(error) => Err(error),
      Ok(=written) => awaitUpgrade(
        transport: written,
        handshake: handshake,
        config: config,
        received: bytes.empty,
      ),
    },
  }
}

function awaitUpgrade(
  transport: =Transport,
  handshake: ClientHandshake,
  config: WsConfig,
  received: Bytes,
): Result<=WsClient, WsError> {
  return match readTransport(transport: transport) {
    TransportReadFailed(error) => Err(error),
    TransportData(=open, contents) => {
      let buffer = bytes.concat(left: received, right: contents)
      produce match finishClient(handshake: handshake, config: config, received: buffer) {
        ClientReady(=codec) => Ok(WsClient(transport: open, codec: codec)),
        ClientNeedsInput => awaitUpgrade(
          transport: open,
          handshake: handshake,
          config: config,
          received: buffer,
        ),
        ClientRejected(error) => {
          closeTransport(transport: open)
          produce Err(error)
        },
      }
    },
  }
}

/// Send one message or control frame, with any pong that is due.
export function clientSend(client: =WsClient, outbound: Outbound): =ClientSendStep {
  let WsClient(=transport, =codec) = client
  return match send(codec: codec, outbound: outbound) {
    WsSendRejected(=unchanged, error) => ClientSendRejected(
      client: WsClient(transport: transport, codec: unchanged),
      error: error,
    ),
    WsQueued(=queued) => match flushClient(client: WsClient(transport: transport, codec: queued)) {
      Ok(=flushed) => ClientSent(client: flushed),
      Err(error) => ClientSendFailed(error: error),
    },
  }
}

/// Block until the next event, answering pings and Close along the way.
export function clientNext(client: =WsClient): =ClientStep {
  let WsClient(=transport, =codec) = client
  return match next(codec: codec) {
    WsReceived(=ready, event) => ClientReceived(
      client: WsClient(transport: transport, codec: ready),
      event: event,
    ),
    WsNeedsInput(=waiting) => match flushClient(
      client: WsClient(transport: transport, codec: waiting),
    ) {
      Err(error) => ClientFailed(error: error),
      Ok(=flushed) => {
        let WsClient(=open, =idle) = flushed
        produce match readTransport(transport: open) {
          TransportReadFailed(error) => {
            discard(codec: idle)
            produce ClientFailed(error: error)
          },
          TransportData(=readable, contents) => clientNext(client: WsClient(
            transport: readable,
            codec: receive(codec: idle, chunk: contents),
          )),
        }
      },
    },
    WsPeerClosed(=finished, status) => {
      finishTransport(client: WsClient(transport: transport, codec: finished))
      produce ClientClosed(status: status)
    },
    WsFailed(=finished, error) => {
      finishTransport(client: WsClient(transport: transport, codec: finished))
      produce ClientFailed(error: error)
    },
  }
}

/// Drop the connection without a closing handshake.
export function abandonClient(client: =WsClient): void {
  let WsClient(=transport, =codec) = client
  discard(codec: codec)
  return closeTransport(transport: transport)
}

/// Write the final Close frame and release the transport. The outcome is
/// already decided and the peer may be gone, so a failed write changes nothing.
function finishTransport(client: =WsClient): void {
  return match flushClient(client: client) {
    Ok(=flushed) => abandonClient(client: flushed),
    Err(_) => void,
  }
}

function flushClient(client: =WsClient): Result<=WsClient, WsError> {
  let WsClient(=transport, =codec) = client
  let WsOutput(=taken, contents) = takeOutput(codec: codec)
  return match writeTransport(transport: transport, contents: contents, offset: 0) {
    Ok(=written) => Ok(WsClient(transport: written, codec: taken)),
    Err(error) => {
      discard(codec: taken)
      produce Err(error)
    },
  }
}

/// A failed write releases the transport. Plain sockets are given bounded
/// slices because each partial write copies the rest of what it was given.
function writeTransport(
  transport: =Transport,
  contents: Bytes,
  offset: Int,
): Result<=Transport, WsError> {
  let length = bytes.length(of: contents)
  if (offset >= length) {
    return Ok(transport)
  }
  return match transport {
    SecureTransport(=stream, timeoutMilliseconds) => match tls.write(
      stream: stream,
      contents: contents,
      timeoutMilliseconds: timeoutMilliseconds,
    ) {
      TlsWritten(=written) => Ok(SecureTransport(
        stream: written,
        timeoutMilliseconds: timeoutMilliseconds,
      )),
      TlsWriteFailed(=reactor, error) => {
        let _ = net.close(reactor: reactor)
        produce Err(TlsFailed(error: error))
      },
    },
    PlainTransport(=socket) => {
      let end = sum(left: offset, right: writeBytes)
      produce match tcp.write(
        socket: socket,
        contents: bytes.slice(of: contents, from: offset, to: end),
      ) {
        SocketWriteFailed(error) => Err(SocketFailed(error: error)),
        SocketWritten(=written) => writeTransport(
          transport: PlainTransport(socket: written),
          contents: contents,
          offset: end,
        ),
      }
    },
  }
}

/// End of stream is a failure here: a WebSocket ends with a Close frame.
function readTransport(transport: =Transport): =TransportRead {
  return match transport {
    PlainTransport(=socket) => match tcp.read(socket: socket, maximumBytes: readBytes) {
      SocketData(=open, contents) => TransportData(
        transport: PlainTransport(socket: open),
        contents: contents,
      ),
      SocketEnd(=ended) => {
        closeTransport(transport: PlainTransport(socket: ended))
        produce TransportReadFailed(error: ConnectionLost)
      },
      SocketReadFailed(error) => TransportReadFailed(error: SocketFailed(error: error)),
    },
    SecureTransport(=stream, timeoutMilliseconds) => match tls.read(
      stream: stream,
      maximumBytes: readBytes,
      timeoutMilliseconds: timeoutMilliseconds,
    ) {
      TlsData(=open, contents) => TransportData(
        transport: SecureTransport(stream: open, timeoutMilliseconds: timeoutMilliseconds),
        contents: contents,
      ),
      TlsEnd(=ended) => {
        closeTransport(transport: SecureTransport(
          stream: ended,
          timeoutMilliseconds: timeoutMilliseconds,
        ))
        produce TransportReadFailed(error: ConnectionLost)
      },
      TlsReadFailed(=reactor, error) => {
        let _ = net.close(reactor: reactor)
        produce TransportReadFailed(error: TlsFailed(error: error))
      },
    },
  }
}

/// The WebSocket outcome is already known here, and peers commonly end TCP
/// without a TLS close_notify after a Close frame, so close errors carry no
/// information; every resource is released regardless.
function closeTransport(transport: =Transport): void {
  match transport {
    PlainTransport(=socket) => {
      let _ = tcp.close(socket: socket)
      produce void
    },
    SecureTransport(=stream, _) => {
      let _ = tls.close(stream: stream)
      produce void
    },
  }
  return void
}

function sum(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("WebSocket byte count invariant"),
  }
}
