import { freeze, Ok, Err } from "../ono_runtime.mjs";

// Fixture-grade web/http (M6): deterministic mock data for §17 / node runs.
// No real network. Documented R-M6-4.

export function HttpError(message) {
  return freeze({ tag: "HttpError", message });
}

// Opaque Response handle: { body } — abstract in Ono, not Dynamic.
function Response(body) {
  return { body };
}

const FIXTURE_BODY = freeze([
  freeze({ name: "ana", active: true }),
  freeze({ name: "bo", active: false }),
  freeze({ name: "cy", active: true }),
]);

export function get(url) {
  // Always succeeds with fixture payload; url is ignored for determinism.
  void url;
  return Promise.resolve(Ok(Response(FIXTURE_BODY)));
}

export function json(of, using) {
  // `using` is a Decoder (function).
  return using(of.body);
}
