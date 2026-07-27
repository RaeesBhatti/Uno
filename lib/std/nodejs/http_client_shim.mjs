// Thin host HTTP client via global fetch (Node 18+).
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

async function loadRuntime() {
  const candidates = [
    path.resolve(__dirname, "../../runtime/ono_runtime.mjs"),
  ];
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

/**
 * @param {string} method
 * @param {string} url
 * @param {string} headersJson JSON object string
 * @param {string} body
 */
export async function request(method, url, headersJson, body) {
  try {
    let headers = {};
    try {
      headers = JSON.parse(headersJson || "{}");
    } catch (e) {
      return Err(freeze({ tag: "HttpClientError", message: "bad headers json" }));
    }
    const res = await fetch(String(url), {
      method: String(method || "GET"),
      headers,
      body: method === "GET" || method === "HEAD" ? undefined : String(body ?? ""),
    });
    const text = await res.text();
    return Ok(
      freeze({
        status: Number(res.status),
        body: text,
      }),
    );
  } catch (e) {
    return Err(
      freeze({
        tag: "HttpClientError",
        message: e && e.message ? String(e.message) : String(e),
      }),
    );
  }
}
