// web:net/ws — browser WebSocket transport with an opaque, generation-
// checked host capability. RFC 6455 framing remains in `uno:websocket`; the
// browser owns TLS, masking, ping/pong, and network scheduling.

import "uno:bytes"
import { type Bytes } from "uno:bytes"

export type Socket = Socket(private handle: String)

/// Whether the closing handshake completed.
export type Closure =
  | CleanClose
  | AbnormalClose

export type Event =
  | Opened(protocol: String)
  | TextMessage(value: String)
  | BinaryMessage(value: Bytes)
  | Closed(code: Int, reason: String, closure: Closure)
  | Failed(message: String)

export type WebSocketError = WebSocketError(message: String)

extern "./ws_shim.mjs" {
  function open as rawOpen(
    url: String,
    protocols: List<String>,
    receive: (event: Event) => void,
  ): Result<Socket, WebSocketError>
  function openSameOrigin as rawOpenSameOrigin(
    path: String,
    protocols: List<String>,
    receive: (event: Event) => void,
  ): Result<Socket, WebSocketError>
  function sendText as rawSendText(socket: Socket, value: String): Result<void, WebSocketError>
  function sendBytes as rawSendBytes(socket: Socket, value: Bytes): Result<void, WebSocketError>
  function close as rawClose(
    socket: Socket,
    code: Int,
    reason: String,
  ): Result<void, WebSocketError>
}

/// Connect to an absolute-path WebSocket endpoint on the document origin.
/// The host derives `ws:` versus `wss:` from the current page explicitly.
export function openSameOrigin(
  path: String,
  protocols: List<String>,
  receive: (event: Event) => void,
): Result<Socket, WebSocketError> {
  return rawOpenSameOrigin(path: path, protocols: protocols, receive: receive)
}

/// Begin connecting. `protocols` is explicit; pass `[]` when no subprotocol is
/// required. Every terminal path produces exactly one `Closed` event; setup
/// failures return `Err` before a capability is created.
export function open(
  url: String,
  protocols: List<String>,
  receive: (event: Event) => void,
): Result<Socket, WebSocketError> {
  return rawOpen(url: url, protocols: protocols, receive: receive)
}

export function sendText(socket: Socket, value: String): Result<void, WebSocketError> {
  return rawSendText(socket: socket, value: value)
}

export function sendBytes(socket: Socket, value: Bytes): Result<void, WebSocketError> {
  return rawSendBytes(socket: socket, value: value)
}

/// Initiate the closing handshake. RFC 6455 application close codes must be
/// 1000 or in 3000..4999; invalid codes and overlong UTF-8 reasons are rejected.
export function close(
  socket: Socket,
  code: Int,
  reason: String,
): Result<void, WebSocketError> {
  return rawClose(socket: socket, code: code, reason: reason)
}
