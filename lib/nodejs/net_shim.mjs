// Node TCP shim for lib/nodejs/net.ono.
// Returns §14 Result / Option shapes; single-ctor NetError is a tag-free { message }.
// No dependency on the Ono runtime path (works from source tree or build out).
//
// TCP only: listen / port / close / onData / read / write / end / destroy.
// No HTTP, no framing, no clocks, no protocol buffers.

import net from "node:net";

function Ok(value) {
  return Object.freeze({ tag: "Ok", value });
}

function Err(value) {
  return Object.freeze({ tag: "Err", value });
}

function Some(value) {
  return Object.freeze({ tag: "Some", value });
}

const None = Object.freeze({ tag: "None" });

// Nullary ADT token for side-effect completion (R-NO-PROP).
const Handled = Object.freeze({ tag: "Handled" });

function netError(message) {
  return Object.freeze({ message: String(message) });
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
 */
function ensureReadSetup(sock, s) {
  if (s.setup) return;
  s.setup = true;
  sock.setEncoding("utf8");
  sock.pause();
  sock.on("data", (chunk) => {
    s.buffer += String(chunk);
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

  if (s.buffer.length > 0) {
    const p = s.pending;
    s.pending = null;
    const take = Math.min(p.max, s.buffer.length);
    const chunk = s.buffer.slice(0, take);
    s.buffer = s.buffer.slice(take);
    p.resolve(Ok(Some(chunk)));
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
 * @param {number} port
 * @param {(conn: import("node:net").Socket) => void} onConn
 */
export function listen(port, onConn) {
  try {
    const server = net.createServer((socket) => {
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
    server.listen(port);
    return Ok(server);
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
}

/** @param {import("node:net").Server} of */
export function port(of) {
  const addr = of.address();
  if (addr && typeof addr === "object" && typeof addr.port === "number") {
    return addr.port;
  }
  return 0;
}

/** @param {import("node:net").Server} of */
export function close(of) {
  try {
    of.close();
  } catch {
    // already closed
  }
  return Handled;
}

/**
 * @param {import("node:net").Socket} of
 * @param {(chunk: string) => void} handle
 */
export function onData(of, handle) {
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
  return Handled;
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
    ensureReadSetup(of, s);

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
 * @param {import("node:net").Socket} of
 * @param {string} data
 */
export function write(of, data) {
  try {
    of.write(String(data));
    return Ok(Handled);
  } catch (e) {
    return Err(netError(e && e.message ? e.message : e));
  }
}

/** @param {import("node:net").Socket} of */
export function end(of) {
  try {
    of.end();
  } catch {
    // ignore
  }
  return Handled;
}

/** @param {import("node:net").Socket} of */
export function destroy(of) {
  try {
    of.destroy();
  } catch {
    // ignore
  }
  // Mark read state ended so a pending pull resolves EOF/Err cleanly.
  const s = readStates.get(of);
  if (s) {
    s.ended = true;
    if (s.pending && !s.errored) {
      // Prefer EOF-style completion after hard close with no prior error.
      fulfillRead(of, s);
    }
  }
  return Handled;
}
