import { Some, None, Ok, Err, nullaryCtor, isList, list } from "../../uno_runtime.mjs";

const OutOfRange = nullaryCtor("OutOfRange");

export const empty = new Uint8Array(0);

// Consume the same Storage + Reservation protocol as the native adoption
// leaf. Bytes owns publication policy on both targets.
export function adoptMallocStorage(storage, initializedBytes, reservation) {
  if (reservation === null || typeof reservation !== "object"
      || reservation.active !== true
      || !Number.isSafeInteger(reservation.bytes)
      || storage === null || typeof storage !== "object"
      || storage.active !== true
      || !(storage.bytes instanceof Uint8Array)
      || storage.bytes.byteLength !== reservation.bytes
      || !Number.isSafeInteger(initializedBytes)
      || initializedBytes < 0
      || initializedBytes >= reservation.bytes
      || storage.bytes[initializedBytes] !== 0) {
    throw new TypeError("invalid managed storage adoption");
  }
  reservation.active = false;
  storage.active = false;
  return storage.bytes.subarray(0, initializedBytes);
}

export { adoptMallocStorage as adoptStorage };

export function length(of) {
  return of.byteLength;
}

export function concat(left, right) {
  const out = new Uint8Array(left.byteLength + right.byteLength);
  out.set(left, 0);
  out.set(right, left.byteLength);
  return out;
}

// Browser engines may optimize JS loops: this is a fixed traversal, not a
// machine-code constant-time guarantee. Native uses a volatile byte loop.
export function constantTimeEqual(left, right) {
  if (!(left instanceof Uint8Array) || !(right instanceof Uint8Array)) {
    throw new TypeError("bytes.constantTimeEqual expects Bytes operands");
  }
  if (left.length !== right.length) return false;
  let difference = 0;
  for (let index = 0; index < left.length; index++) difference |= left[index] ^ right[index];
  return difference === 0;
}

export function concatAll(chunks) {
  if (!isList(chunks)) throw new TypeError("bytes.concatAll expects a List<Bytes>");
  const values = chunks;
  let total = 0;
  for (const chunk of values) {
    if (!(chunk instanceof Uint8Array)) {
      throw new TypeError("bytes.concatAll expects Bytes chunks");
    }
    total += chunk.byteLength;
    if (!Number.isSafeInteger(total)) {
      throw new RangeError("bytes.concatAll length overflow");
    }
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of values) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return out;
}

export function slice(of, from, to) {
  return of.slice(from, to);
}

export function indexOf(haystack, needle, from) {
  const start = Math.max(0, Number(from));
  const width = needle.byteLength;
  if (!Number.isSafeInteger(start) || start > haystack.byteLength) return None;
  if (width === 0) return Some(start);
  if (width > haystack.byteLength - start) return None;
  if (width === 1) {
    const found = haystack.indexOf(needle[0], start);
    return found < 0 ? None : Some(found);
  }
  const skip = new Uint32Array(256);
  skip.fill(width);
  for (let index = 0; index < width - 1; index++) {
    skip[needle[index]] = width - 1 - index;
  }
  let index = start;
  const final = haystack.byteLength - width;
  while (index <= final) {
    let offset = width - 1;
    while (haystack[index + offset] === needle[offset]) {
      if (offset === 0) return Some(index);
      offset--;
    }
    index += skip[haystack[index + width - 1]];
  }
  return None;
}

export function get(of, at) {
  if (!Number.isInteger(at) || at < 0 || at >= of.byteLength) return None;
  return Some(of[at]);
}

export function fromUtf8(of) {
  return new TextEncoder().encode(of);
}

export function toUtf8(of) {
  try {
    return Some(new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(of));
  } catch {
    return None;
  }
}

export function fromIntList(of) {
  if (!isList(of)) throw new TypeError("bytes.fromIntList expects a List<Int>");
  const out = new Uint8Array(of.length);
  let index = 0;
  for (const value of of) {
    if (!Number.isSafeInteger(value)) throw new TypeError("bytes.fromIntList expects Int elements");
    if (value < 0 || value > 255) return Err(OutOfRange);
    out[index++] = value;
  }
  return Ok(out);
}

export function u8List(of) {
  if (!isList(of)) throw new TypeError("bytes.u8List expects a List<Int>");
  return Uint8Array.from(of, (value) => value & 0xff);
}

export function toIntList(of) {
  return list(Array.from(of, (value) => Number(value)));
}

export function u8(of) {
  return new Uint8Array([Number(of) & 0xff]);
}

export function i32Be(of) {
  const n = Number(of) | 0;
  return new Uint8Array([
    (n >>> 24) & 0xff,
    (n >>> 16) & 0xff,
    (n >>> 8) & 0xff,
    n & 0xff,
  ]);
}

export function i16Be(of) {
  const n = Number(of) | 0;
  return new Uint8Array([(n >>> 8) & 0xff, n & 0xff]);
}

export function readI32Be(of, at) {
  const i = Number(at);
  if (!Number.isSafeInteger(i) || i < 0 || i + 4 > of.byteLength) {
    return Err(OutOfRange);
  }
  const value =
    ((of[i] << 24) | (of[i + 1] << 16) | (of[i + 2] << 8) | of[i + 3]) | 0;
  return Ok(value);
}

export function readI16Be(of, at) {
  const i = Number(at);
  if (!Number.isSafeInteger(i) || i < 0 || i + 2 > of.byteLength) {
    return Err(OutOfRange);
  }
  const value = (of[i] << 8) | of[i + 1];
  return Ok(value & 0x8000 ? value - 0x10000 : value);
}

export function readU8(of, at) {
  const i = Number(at);
  if (!Number.isSafeInteger(i) || i < 0 || i >= of.byteLength) {
    return Err(OutOfRange);
  }
  return Ok(of[i]);
}
