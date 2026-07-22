// App-local dumb buffer + wall clock for examples/http_server.
// Zero HTTP knowledge: append → step → write/slice/end/destroy only.
// Date is IMF-fixdate via Date.toUTCString().

/**
 * Dumb buffered step driver (no protocol knowledge).
 *
 * Accumulates UTF-8 text. On each data event, calls `step(buf)` in a loop:
 *   Wait                         — return; keep buffer
 *   Respond(data, consume, close)— write data; slice consume; end if close else continue
 *   Close                        — end; return
 *   Die                          — destroy; return
 *
 * BufferStep is a multi-ctor Ono ADT: `{ tag: "Wait"|"Close"|"Die" }` or
 * `{ tag: "Respond", data, consume, close }`.
 *
 * @param {import("node:net").Socket} of
 * @param {(buf: string) => { tag: string, data?: string, consume?: number, close?: boolean }} step
 */
export function onBufferStep(of, step) {
  of.setEncoding("utf8");
  let buf = "";
  let closed = false;

  const markClosed = () => {
    closed = true;
  };

  const destroyConn = () => {
    if (closed) return;
    closed = true;
    try {
      of.destroy();
    } catch {
      // ignore
    }
  };

  const endConn = () => {
    if (closed) return;
    closed = true;
    try {
      of.end();
    } catch {
      // ignore
    }
  };

  of.on("error", markClosed);
  of.on("close", markClosed);

  of.on("data", (chunk) => {
    if (closed) return;
    buf += String(chunk);

    // Drain as many complete steps as the pure callback allows (pipelining).
    while (!closed) {
      let instruction;
      try {
        instruction = step(buf);
      } catch (e) {
        const err = new Error(e && e.message ? e.message : String(e));
        err.name = "OnoPanic";
        throw err;
      }

      if (!instruction || typeof instruction !== "object") {
        destroyConn();
        return;
      }

      const tag = instruction.tag;
      if (tag === "Wait") {
        return;
      }
      if (tag === "Close") {
        endConn();
        return;
      }
      if (tag === "Die") {
        destroyConn();
        return;
      }
      if (tag === "Respond") {
        const data = instruction.data == null ? "" : String(instruction.data);
        const consume = Number(instruction.consume);
        const close = Boolean(instruction.close);
        try {
          of.write(data);
        } catch {
          destroyConn();
          return;
        }
        if (!Number.isFinite(consume) || consume < 0) {
          destroyConn();
          return;
        }
        buf = buf.slice(consume);
        if (close) {
          endConn();
          return;
        }
        // else: continue while-loop with leftover buf (next request / pipeline)
        continue;
      }
      // Unknown tag — treat as fatal (binding bug).
      destroyConn();
      return;
    }
  });

  return true;
}

/** HTTP-date (IMF-fixdate via toUTCString). No protocol logic. */
export function httpDate() {
  return new Date().toUTCString();
}
