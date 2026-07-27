// nodejs:sse host — bind a Conn and write preformatted strings only.
// Framing lives in sse.ono (pure Ono).
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

async function loadRuntime() {
  const candidates = [path.resolve(__dirname, "../../runtime/ono_runtime.mjs")];
  for (const c of candidates) {
    try {
      return await import(pathToFileURL(c).href);
    } catch {
      /* next */
    }
  }
  return {
    Ok: (v) => Object.freeze({ tag: "Ok", value: v }),
    Err: (v) => Object.freeze({ tag: "Err", value: v }),
    freeze: Object.freeze,
  };
}

const { Ok, Err, freeze } = await loadRuntime();

/** @type {import('node:net').Socket | null} */
let bound = null;

function err(message) {
  return Err(freeze({ tag: "SseError", message: String(message) }));
}

export function bind(conn) {
  bound = conn;
  return Ok(null);
}

export function unbind(_unused) {
  bound = null;
  return Ok(null);
}

/** Write a fully framed string already built in Ono. */
export function writeRaw(data) {
  if (!bound) {
    // No active stream: no-op success so agent.fire is safe outside SSE turns.
    return Ok(null);
  }
  try {
    bound.write(String(data ?? ""));
    if (typeof bound.uncork === "function") bound.uncork();
    return Ok(null);
  } catch (e) {
    return err(e && e.message ? e.message : e);
  }
}
