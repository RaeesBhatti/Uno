// Web implementation of uno:bytes/builder storage operations. The public
// linear protocol and range validation are shared with POSIX in
// bytes/builder.uno; JavaScript supplies the growable contiguous backing.
import { nullaryCtor, panic, shapeCtor } from "../../../runtime/uno_runtime.mjs";
// The portable runtime is always emitted; ./bytes_shim.mjs is emitted only
// when uno:bytes itself is source-implemented, which it is not on web.
import { adoptMallocStorage, empty } from "../../../runtime/std/uno/bytes.web.mjs";
import { release, reserve } from "../ffi/storage_shim.mjs";

const encoder = new TextEncoder();
const firstAllocationBytes = 256;
const hostHandle = Symbol.for("uno.host.handle");

function active(builder) {
  if (builder === null || typeof builder !== "object" || builder.active !== true) {
    panic("byte builder has already been consumed");
  }
  return builder;
}

function consume(builder) {
  const target = active(builder);
  release(target.reservation);
  target.storage.active = false;
  target.active = false;
  target.storage = null;
  target.reservation = null;
  target.length = 0;
  return target;
}

function appended(builder) {
  return shapeCtor("Appended", { builder });
}

function limitExceeded(builder) {
  return shapeCtor("BuilderFailed", { builder, error: nullaryCtor("LimitExceeded") });
}

function storage(bytes) {
  return { [hostHandle]: true, active: true, bytes };
}

// Reserve room for `extra` more bytes plus the adoption terminator, doubling
// up to the declared maximum. Returns false when `extra` exceeds the limit.
function makeRoom(target, extra) {
  if (extra > target.maximumBytes - target.length) return false;
  const required = target.length + extra + 1;
  const currentCapacity = target.storage.bytes.byteLength;
  if (required <= currentCapacity) return true;
  const maximumCapacity = target.maximumBytes + 1;
  let capacity = currentCapacity;
  while (capacity < required) {
    capacity = capacity >= Math.floor(maximumCapacity / 2) ? maximumCapacity : capacity * 2;
  }
  const nextReservation = reserve(capacity);
  let next;
  try {
    next = new Uint8Array(capacity);
  } catch {
    release(nextReservation);
    consume(target);
    panic("byte builder allocation failed");
  }
  next.set(target.storage.bytes.subarray(0, target.length));
  release(target.reservation);
  target.storage.active = false;
  target.storage = storage(next);
  target.reservation = nextReservation;
  return true;
}

export function allocate(maximumBytes) {
  const capacity = maximumBytes <= firstAllocationBytes ? maximumBytes + 1 : firstAllocationBytes;
  const reservation = reserve(capacity);
  let bytes;
  try {
    bytes = new Uint8Array(capacity);
  } catch {
    release(reservation);
    panic("byte builder allocation failed");
  }
  return {
    [hostHandle]: true,
    active: true,
    storage: storage(bytes),
    reservation,
    length: 0,
    maximumBytes,
  };
}

export function appendBytes(builder, data) {
  const target = active(builder);
  if (!makeRoom(target, data.byteLength)) return limitExceeded(target);
  target.storage.bytes.set(data, target.length);
  target.length += data.byteLength;
  return appended(target);
}

// Store the low `width` bytes of `high * 2^32 + low`; `high` and `low` are
// each within 0..2^32-1, so `>>>` sees them as exact unsigned 32-bit words.
function appendOrdered(builder, high, low, width, bigEndian) {
  const target = active(builder);
  if (!makeRoom(target, width)) return limitExceeded(target);
  const out = target.storage.bytes;
  const at = target.length;
  for (let index = 0; index < width; index += 1) {
    const word = index < 4 ? low : high;
    const octet = (word >>> (8 * (index % 4))) & 255;
    out[bigEndian ? at + width - 1 - index : at + index] = octet;
  }
  target.length = at + width;
  return appended(target);
}

export function appendBigEndian(builder, high, low, width) {
  return appendOrdered(builder, high, low, width, true);
}

export function appendLittleEndian(builder, high, low, width) {
  return appendOrdered(builder, high, low, width, false);
}

// Exact UTF-8 length of a JS string, matching TextEncoder (a lone surrogate
// encodes as U+FFFD, 3 bytes), so limits are checked before any allocation.
function utf8Length(text) {
  let count = 0;
  for (let index = 0; index < text.length; index += 1) {
    const unit = text.charCodeAt(index);
    if (unit < 0x80) {
      count += 1;
    } else if (unit < 0x800) {
      count += 2;
    } else if (unit >= 0xd800 && unit <= 0xdbff && index + 1 < text.length
        && (text.charCodeAt(index + 1) & 0xfc00) === 0xdc00) {
      count += 4;
      index += 1;
    } else {
      count += 3;
    }
  }
  return count;
}

export function appendUtf8(builder, text) {
  const target = active(builder);
  const extra = utf8Length(text);
  if (!makeRoom(target, extra)) return limitExceeded(target);
  const end = target.length + extra;
  const { written } = encoder.encodeInto(text, target.storage.bytes.subarray(target.length, end));
  if (written !== extra) panic("byte builder UTF-8 length invariant");
  target.length = end;
  return appended(target);
}

export function measure(builder) {
  const target = active(builder);
  return shapeCtor("MeasuredByteBuilder", { builder: target, length: target.length });
}

export function finish(builder) {
  const target = active(builder);
  if (target.length === 0) {
    consume(target);
    return empty;
  }
  target.storage.bytes[target.length] = 0;
  const result = adoptMallocStorage(target.storage, target.length, target.reservation);
  target.active = false;
  target.storage = null;
  target.reservation = null;
  target.length = 0;
  return result;
}

export function discard(builder) {
  consume(builder);
}
