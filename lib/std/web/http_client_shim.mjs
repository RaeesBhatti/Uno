// Outbound HTTP via global fetch. Wire format matches web:http_client types.
import { Ok, Err, freeze } from "../../runtime/ono_runtime.mjs";

/**
 * @param {string} method
 * @param {string} url
 * @param {ReadonlyArray<{ name?: string, value?: string }>} headersRaw
 * @param {string} body
 */
export async function fetch(method, url, headersRaw, body) {
  try {
    const m = String(method || "GET").toUpperCase();
    const requestedUrl = String(url);
    const res = await globalThis.fetch(requestedUrl, {
      method: m,
      headers: headersToObject(headersRaw),
      body: m === "GET" || m === "HEAD" ? undefined : String(body ?? ""),
    });
    const text = await res.text();
    const outHeaders = [];
    res.headers.forEach((value, name) => {
      outHeaders.push(freeze({ name: String(name), value: String(value) }));
    });
    return Ok(
      freeze({
        status: Number(res.status),
        statusText: String(res.statusText ?? ""),
        url: String(res.url || requestedUrl),
        headersRaw: Object.freeze(outHeaders),
        body: text,
      }),
    );
  } catch (e) {
    return Err(
      freeze({
        message: e && e.message ? String(e.message) : String(e),
      }),
    );
  }
}

/**
 * @param {ReadonlyArray<{ name?: string, value?: string }> | null | undefined} headers
 * @returns {Record<string, string>}
 */
function headersToObject(headers) {
  const out = {};
  if (!Array.isArray(headers)) return out;
  for (const h of headers) {
    if (!h || typeof h !== "object") continue;
    const name = h.name != null ? String(h.name) : "";
    const value = h.value != null ? String(h.value) : "";
    if (name) out[name] = value;
  }
  return out;
}
