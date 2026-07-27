import net from "node:net";
import { Some, None, Ok, Err, freeze } from "../../runtime/ono_runtime.mjs";

// Node TCP for lib/nodejs/net.ono.
// Empty success is Ono void → JS null inside Ok (codegen R-VOID).

function netError(message) {
  return freeze({ message: String(message) });
}

/** @typedef {{ pending: null | { resolve: (v: unknown) => void, max: number }, buffer: string, ended: boolean, errored: null | Error, setup: boolean }} ReadState */

/** @type {WeakMap<object, ReadState>} */
const readStates = new WeakMap();

/**
 * @param {import("node:net").Socket} sock
 * @returns {ReadState}
 */
function getReadState(sock) {
  let s = readStates.get(sock);
  if (!s) {
    s = {
      pending: null,
      buffer: "",
      ended: false,
      errored: null,
      setup: false,
      mode: "utf8",
    };
    readStates.set(sock, s);
  }
  return s;
}

/**
 * Wire data/end/error once; start paused so the kernel buffer does not grow
 * without a pending pull-read.
 * @param {import("node:net").Socket} sock
 * @param {ReadState} s
 * @param {"utf8" | "binary"} mode
 */
function ensureReadSetup(sock, s, mode) {
  if (s.setup) return;
  s.setup = true;
  s.mode = mode || "utf8";
  if (s.mode === "utf8") {
    sock.setEncoding("utf8");
    s.buffer = "";
  } else {
    // Binary: leave encoding unset; buffer is Uint8Array chunks.
    s.buffer = Buffer.alloc(0);
  }
  sock.pause();
  sock.on("data", (chunk) => {
    if (s.mode === "binary") {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      s.buffer = Buffer.concat([s.buffer, buf]);
    } else {
      s.buffer += String(chunk);
    }
    sock.pause();
    fulfillRead(sock, s);
  });
  sock.on("end", () => {
    s.ended = true;
    fulfillRead(sock, s);
  });
  sock.on("error", (e) => {
    s.errored = e instanceof Error ? e : new Error(String(e));
    fulfillRead(sock, s);
  });
  sock.on("close", () => {
    s.ended = true;
    fulfillRead(sock, s);
  });
}

/**
 * @param {import("node:net").Socket} sock
 * @param {ReadState} s
 */
function fulfillRead(sock, s) {
  if (!s.pending) return;

  if (s.errored) {
    const p = s.pending;
    s.pending = null;
    p.resolve(Err(netError(s.errored.message || String(s.errored))));
    return;
  }

  const binary = s.mode === "binary";
  const len = binary ? s.buffer.length : s.buffer.length;
  if (len > 0) {
    const p = s.pending;
    s.pending = null;
    const take = Math.min(p.max, len);
    if (binary) {
      const chunk = s.buffer.subarray(0, take);
      s.buffer = s.buffer.subarray(take);
      // Ono Bytes = Uint8Array
      p.resolve(Ok(Some(new Uint8Array(chunk))));
    } else {
      const chunk = s.buffer.slice(0, take);
      s.buffer = s.buffer.slice(take);
      p.resolve(Ok(Some(chunk)));
    }
    return;
  }

  if (s.ended) {
    const p = s.pending;
    s.pending = null;
    p.resolve(Ok(None));
    return;
  }

  // Wait for more data under flow control.
  sock.resume();
}

/**
 * AsyncResult: Promise of Result. Resolves after the server is listening so
 * Listener.port is always the OS-bound port.
 *
 * @param {number} port
 * @param {(conn: import("node:net").Socket) => void} onConn
 * @returns {Promise<object>}
 */
export function listen(port, onConn) {
  return new Promise((resolve) => {
    let server;
    try {
      server = net.createServer((socket) => {
        try {
          onConn(socket);
        } catch (e) {
          // Undeclared throw from Ono callback is a binding/program bug (§12.3).
          const err = new Error(
            e && e.message ? e.message : String(e),
          );
          err.name = "OnoPanic";
          throw err;
        }
      });
    } catch (e) {
      resolve(Err(netError(e && e.message ? e.message : e)));
      return;
    }

    const onError = (e) => {
      server.off("listening", onListening);
      resolve(Err(netError(e && e.message ? e.message : e)));
    };
    const onListening = () => {
      server.off("error", onError);
      const addr = server.address();
      const bound =
        addr && typeof addr === "object" && typeof addr.port === "number"
          ? addr.port
          : Number(port);
      // Single-ctor shape: public port + private server handle (Ono Listener).
      // Shallow freeze only — deep-freeze would freeze the Node Server.
      resolve(Ok(Object.freeze({ port: bound, server })));
    };

    server.once("error", onError);
    server.once("listening", onListening);
    try {
      server.listen(port);
    } catch (e) {
      server.off("error", onError);
      server.off("listening", onListening);
      resolve(Err(netError(e && e.message ? e.message : e)));
    }
  });
}

/**
 * Bind on an explicit host (e.g. `"127.0.0.1"`).
 * @param {string} host
 * @param {number} port
 * @param {(conn: import("node:net").Socket) => void} onConn
 */
export function listenAt(host, port, onConn) {
  return new Promise((resolve) => {
    const server = net.createServer((socket) => {
      onConn(socket);
    });
    const onError = (e) => {
      server.off("listening", onListening);
      resolve(Err(netError(e && e.message ? e.message : e)));
    };
    const onListening = () => {
      server.off("error", onError);
      const addr = server.address();
      const bound =
        addr && typeof addr === "object" && typeof addr.port === "number"
          ? addr.port
          : Number(port);
      resolve(Ok(Object.freeze({ port: bound, server })));
    };

    server.once("error", onError);
    server.once("listening", onListening);
    try {
      server.listen(port, host == null ? undefined : String(host));
    } catch (e) {
      server.off("error", onError);
      server.off("listening", onListening);
      resolve(Err(netError(e && e.message ? e.message : e)));
    }
  });
}

/**
 * @param {import("node:net").Server} of
 *   private Listener.server field (raw Node Server)
 */
export function close(of) {
  try {
    of.close();
    return Ok(null);
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
}

/**
 * @param {import("node:net").Socket} of
 * @param {(chunk: string) => void} handle
 */
export function onData(of, handle) {
  try {
    if (!of || typeof of.on !== "function") {
      return Err(netError("onData: invalid connection"));
    }
    of.setEncoding("utf8");
    of.on("data", (chunk) => {
      try {
        handle(String(chunk));
      } catch (e) {
        const err = new Error(e && e.message ? e.message : String(e));
        err.name = "OnoPanic";
        throw err;
      }
    });
    return Ok(null);
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
}

/**
 * Pull-based read: Promise of Result-shaped value (R-M6-1).
 * Ok(Some(chunk)) | Ok(None) EOF | Err(NetError).
 * At most one outstanding read per socket.
 *
 * @param {import("node:net").Socket} of
 * @param {number} max
 * @returns {Promise<object>}
 */
export function read(of, max) {
  return new Promise((resolve) => {
    const s = getReadState(of);
    ensureReadSetup(of, s, "utf8");

    if (s.pending) {
      resolve(Err(netError("read already in progress")));
      return;
    }

    const maxN = Number(max);
    if (!Number.isFinite(maxN) || maxN <= 0 || !Number.isInteger(maxN)) {
      resolve(Err(netError("invalid read max")));
      return;
    }

    s.pending = { resolve, max: maxN };
    fulfillRead(of, s);
  });
}

/**
 * Binary pull-read (Uint8Array / Ono Bytes). Uses binary mode on the socket.
 * @param {import("node:net").Socket} of
 * @param {number} max
 */
export function readBytes(of, max) {
  return new Promise((resolve) => {
    const s = getReadState(of);
    ensureReadSetup(of, s, "binary");

    if (s.pending) {
      resolve(Err(netError("read already in progress")));
      return;
    }

    const maxN = Number(max);
    if (!Number.isFinite(maxN) || maxN <= 0 || !Number.isInteger(maxN)) {
      resolve(Err(netError("invalid read max")));
      return;
    }

    s.pending = { resolve, max: maxN };
    fulfillRead(of, s);
  });
}

/**
 * Ok(null) = accepted by Node write API (sync). Async socket errors are not
 * reported here (no drain / write-callback channel in v1).
 *
 * @param {import("node:net").Socket} of
 * @param {string} data
 */
export function write(of, data) {
  try {
    of.write(String(data));
    return Ok(null);
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
}

/**
 * Write raw bytes (Uint8Array / Buffer / Ono Bytes).
 * @param {import("node:net").Socket} of
 * @param {Uint8Array | Buffer} data
 */
export function writeBytes(of, data) {
  try {
    const buf =
      data instanceof Uint8Array
        ? Buffer.from(data.buffer, data.byteOffset, data.byteLength)
        : Buffer.from(data);
    of.write(buf);
    return Ok(null);
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
}

/**
 * Outbound TCP client connection (binary mode by default).
 * @param {string} host
 * @param {number} port
 */
export function connect(host, port) {
  return new Promise((resolve) => {
    let settled = false;
    const sock = net.connect({ host: String(host), port: Number(port) }, () => {
      if (settled) return;
      settled = true;
      // Binary socket — no setEncoding.
      const s = getReadState(sock);
      ensureReadSetup(sock, s, "binary");
      resolve(Ok(sock));
    });
    sock.once("error", (e) => {
      if (settled) return;
      settled = true;
      resolve(Err(netError(e && e.message ? e.message : e)));
    });
  });
}

/** @param {import("node:net").Socket} of */
export function end(of) {
  try {
    of.end();
    return Ok(null);
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
}

/** @param {import("node:net").Socket} of */
export function destroy(of) {
  try {
    of.destroy();
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
  // Mark read state ended so a pending pull resolves EOF/Err cleanly.
  const s = readStates.get(of);
  if (s) {
    s.ended = true;
    if (s.pending && !s.errored) {
      fulfillRead(of, s);
    }
  }
  return Ok(null);
}
