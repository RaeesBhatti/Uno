// Web counterpart of the private format-neutral bounded text kernel. Normal
// JSON calls replace their Uno fallback with JSON.parse/JSON.stringify, but
// ESM still resolves every declared extern eagerly.
import { Err, Ok } from "../../../runtime/uno_runtime.mjs";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const maximumLimit = 64 * 1024 * 1024;

function active(builder) {
  if (builder === null || typeof builder !== "object" || builder.active !== true) {
    throw new TypeError("bounded text builder has already been consumed");
  }
  return builder;
}

function append(builder, bytes) {
  const target = active(builder);
  if (bytes.byteLength > target.limit - target.length) {
    target.active = false;
    target.chunks = [];
    return Err(0);
  }
  if (bytes.byteLength !== 0) target.chunks.push(bytes);
  target.length += bytes.byteLength;
  return Ok(target);
}

export function builderCreate(maxBytes) {
  if (!Number.isSafeInteger(maxBytes) || maxBytes < 0 || maxBytes > maximumLimit) {
    throw new RangeError("bounded text limit must be between 0 and 64 MiB");
  }
  return { active: true, limit: maxBytes, length: 0, chunks: [] };
}

export function builderAppendByte(builder, byte) {
  if (!Number.isSafeInteger(byte) || byte < 0 || byte > 255) {
    throw new RangeError("bounded text byte must be between 0 and 255");
  }
  return append(builder, Uint8Array.of(byte));
}

export function builderAppendSlice(builder, source, from, to) {
  if (typeof source !== "string") throw new TypeError("bounded text source must be String");
  const bytes = encoder.encode(source);
  if (!Number.isSafeInteger(from) || !Number.isSafeInteger(to)
      || from < 0 || to < from || to > bytes.byteLength) {
    throw new RangeError("bounded text slice is outside the source string");
  }
  return append(builder, bytes.slice(from, to));
}

export function builderFinish(builder) {
  const target = active(builder);
  target.active = false;
  const output = new Uint8Array(target.length);
  let at = 0;
  for (const chunk of target.chunks) {
    output.set(chunk, at);
    at += chunk.byteLength;
  }
  target.chunks = [];
  return decoder.decode(output);
}
