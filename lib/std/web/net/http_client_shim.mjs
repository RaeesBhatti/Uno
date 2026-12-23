// Outbound HTTP over the optional host Fetch capability.
import { Ok, Err, Some, None, shapeCtor, isList, list, isSome, isNone } from "../../../runtime/uno_runtime.mjs";

export async function fetch(method, url, headers, body) {
  try {
    const response = await globalThis.fetch(url, {
      method,
      headers: fetchHeaders(headers),
      body: fetchBody(body),
    });
    const text = await response.text();
    return Ok(shapeCtor("Response", {
      status: response.status,
      statusText: response.statusText,
      url: response.url,
      headers: list([...response.headers].map(([name, value]) => shapeCtor("Header", { name, value }))),
      body: text,
    }));
  } catch (error) {
    return failure({ operation: "fetch", error });
  }
}

// Use the real Fetch owner: only its six legacy method names normalize;
// extension methods retain their case and invalid/forbidden methods reject.
export function requestMethod(method, url) {
  try {
    if (url.length === 0) throw new TypeError("url is empty");
    const prepared = new globalThis.Request(url, { method, mode: "cors", headers: [], body: null });
    return Ok(prepared.method);
  } catch (error) {
    return failure({ operation: "request", error });
  }
}

function fetchBody(body) {
  if (isNone(body)) return undefined;
  if (isSome(body) && typeof body.value === "string") return body.value;
  throw new TypeError("body must be an Option<String>");
}

export function getHeader(headers, name) {
  try {
    const value = fetchHeaders(headers).get(name);
    return Ok(value === null ? None : Some(value));
  } catch (error) {
    return failure({ operation: "getHeader", error });
  }
}

function fetchHeaders(headers) {
  if (!isList(headers)) throw new TypeError("headers must be a List<Header>");
  const output = new Headers();
  for (const header of headers) {
    if (!header || typeof header.name !== "string" || typeof header.value !== "string") {
      throw new TypeError("each header must have a String name and value");
    }
    output.append(header.name, header.value);
  }
  return output;
}

function failure({ operation, error }) {
  const message = `http_client.${operation}: ${error instanceof Error ? error.message : String(error)}`;
  console.error(message);
  return Err(shapeCtor("HttpClientError", { message }));
}
