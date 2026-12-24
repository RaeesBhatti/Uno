import {
  Ok,
  Err,
  freeze,
  nullaryCtor,
  shapeCtor,
  isList,
} from "../../../runtime/uno_runtime.mjs";

const CleanClose = nullaryCtor("CleanClose");
const AbnormalClose = nullaryCtor("AbnormalClose");
const sockets = new Map();
let nextGeneration = 1;

function error(message) {
  return shapeCtor("WebSocketError", { message: String(message) });
}

function socketValue(handle) {
  return freeze({ handle });
}

function requireSocket(capability) {
  const handle = capability && typeof capability === "object" ? capability.handle : "";
  const socket = sockets.get(handle);
  if (!socket) throw new Error("web:net/ws: stale or closed Socket capability");
  return socket;
}

function deliver(receive, event) {
  try {
    receive(event);
  } catch (cause) {
    console.error("[web:net/ws] Uno event receiver threw", cause);
    queueMicrotask(() => { throw cause; });
  }
}

export function open(url, protocols, receive) {
  try {
    if (typeof WebSocket !== "function") {
      return Err(error("WebSocket API is unavailable"));
    }
    const requestedUrl = String(url);
    const parsed = new URL(requestedUrl, globalThis.location?.href);
    if (parsed.protocol !== "ws:" && parsed.protocol !== "wss:") {
      return Err(error("WebSocket URL must use ws: or wss:"));
    }
    if (!isList(protocols) || protocols.some((value) => typeof value !== "string")) {
      return Err(error("WebSocket protocols must be a List<String>"));
    }
    const handle = `ws:${nextGeneration++}`;
    const socket = new WebSocket(parsed.href, Array.from(protocols));
    socket.binaryType = "arraybuffer";
    sockets.set(handle, socket);
    socket.addEventListener("open", () => {
      deliver(receive, shapeCtor("Opened", { protocol: String(socket.protocol || "") }));
    });
    socket.addEventListener("message", (event) => {
      if (typeof event.data === "string") {
        deliver(receive, shapeCtor("TextMessage", { value: event.data }));
      } else if (event.data instanceof ArrayBuffer) {
        deliver(receive, shapeCtor("BinaryMessage", { value: new Uint8Array(event.data) }));
      } else if (ArrayBuffer.isView(event.data)) {
        deliver(receive, shapeCtor("BinaryMessage", {
          value: new Uint8Array(event.data.buffer, event.data.byteOffset, event.data.byteLength),
        }));
      } else {
        deliver(receive, shapeCtor("Failed", { message: "unsupported WebSocket message body" }));
      }
    });
    socket.addEventListener("error", () => {
      deliver(receive, shapeCtor("Failed", { message: "WebSocket transport error" }));
    });
    socket.addEventListener("close", (event) => {
      sockets.delete(handle);
      deliver(receive, shapeCtor("Closed", {
        code: Number(event.code),
        reason: String(event.reason || ""),
        closure: event.wasClean ? CleanClose : AbnormalClose,
      }));
    });
    return Ok(socketValue(handle));
  } catch (cause) {
    return Err(error(cause && cause.message ? cause.message : cause));
  }
}

export function openSameOrigin(path, protocols, receive) {
  try {
    const value = String(path);
    if (!value.startsWith("/") || value.startsWith("//")) {
      return Err(error("same-origin WebSocket path must start with exactly one /"));
    }
    if (!globalThis.location?.href) {
      return Err(error("same-origin WebSocket requires document location"));
    }
    const documentUrl = new URL(globalThis.location.href);
    if (documentUrl.protocol !== "http:" && documentUrl.protocol !== "https:") {
      return Err(error("same-origin WebSocket requires an http: or https: document location"));
    }
    const url = new URL(value, documentUrl);
    if (url.origin !== documentUrl.origin) {
      return Err(error("same-origin WebSocket path must resolve to the document origin"));
    }
    url.protocol = documentUrl.protocol === "https:" ? "wss:" : "ws:";
    return open(url.href, protocols, receive);
  } catch (cause) {
    return Err(error(cause && cause.message ? cause.message : cause));
  }
}

export function sendText(capability, value) {
  try {
    const socket = requireSocket(capability);
    if (socket.readyState !== WebSocket.OPEN) {
      return Err(error("WebSocket is not open"));
    }
    socket.send(String(value));
    return Ok(null);
  } catch (cause) {
    return Err(error(cause && cause.message ? cause.message : cause));
  }
}

export function sendBytes(capability, value) {
  try {
    const socket = requireSocket(capability);
    if (socket.readyState !== WebSocket.OPEN) {
      return Err(error("WebSocket is not open"));
    }
    if (!(value instanceof Uint8Array)) {
      return Err(error("sendBytes requires Bytes"));
    }
    socket.send(value);
    return Ok(null);
  } catch (cause) {
    return Err(error(cause && cause.message ? cause.message : cause));
  }
}

export function close(capability, code, reason) {
  try {
    const socket = requireSocket(capability);
    const closeCode = Number(code);
    const text = String(reason);
    if (!(closeCode === 1000 || (closeCode >= 3000 && closeCode <= 4999))) {
      return Err(error("close code must be 1000 or in 3000..4999"));
    }
    if (new TextEncoder().encode(text).byteLength > 123) {
      return Err(error("close reason exceeds 123 UTF-8 bytes"));
    }
    socket.close(closeCode, text);
    return Ok(null);
  } catch (cause) {
    return Err(error(cause && cause.message ? cause.message : cause));
  }
}
