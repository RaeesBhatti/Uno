// Node TCP shim for lib/nodejs/net.ono.
// Returns §14 Result shapes; single-ctor NetError is a tag-free { message }.
// No dependency on the Ono runtime path (works from source tree or build out).
//
// TCP only: listen / port / close / onData / write / end.
// No HTTP, no framing, no clocks, no protocol buffers.

import net from "node:net";

function Ok(value) {
  return Object.freeze({ tag: "Ok", value });
}

function Err(value) {
  return Object.freeze({ tag: "Err", value });
}

function netError(message) {
  return Object.freeze({ message: String(message) });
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
  return true;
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
  return true;
}

/**
 * @param {import("node:net").Socket} of
 * @param {string} data
 */
export function write(of, data) {
  try {
    of.write(String(data));
    return Ok(true);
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
  return true;
}
