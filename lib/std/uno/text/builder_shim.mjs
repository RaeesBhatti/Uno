// Web implementation of uno:text/builder. The public linear protocol is the
// same as POSIX; JavaScript supplies the mutable backing and final UTF-8 check.
import { Err, Ok, nullaryCtor, runtimeTrap, shapeCtor } from "../../../runtime/uno_runtime.mjs";
// The portable runtime is always emitted; ./bytes_shim.mjs is emitted only
// when uno:bytes itself is source-implemented, which it is not on web.
import { adoptMallocStorage } from "../../../runtime/std/uno/bytes.web.mjs";
import { release, reserve } from "../ffi/storage_shim.mjs";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const largestLength = Number.MAX_SAFE_INTEGER - 1;
const hostHandle = Symbol.for("uno.host.handle");

function active(builder) {
  if (builder === null || typeof builder !== "object" || builder.active !== true) {
    runtimeTrap("text builder has already been consumed");
  }
  return builder;
}

function consume(builder) {
  const target = active(builder);
  if (target.reservation !== null) release(target.reservation);
  if (target.storage !== null) target.storage.active = false;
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
  return shapeCtor("LimitExceeded", { builder });
}

function capacityFor(current, required, maximum, initial) {
  let capacity = current === 0 ? Math.min(initial, maximum) : current;
  while (capacity < required) capacity = Math.min(maximum, capacity * 2);
  return capacity;
}

function ensure(builder, required) {
  const target = active(builder);
  const currentCapacity = target.storage === null ? 0 : target.storage.bytes.byteLength;
  if (required <= currentCapacity) return target;
  const maximumCapacity = target.maximumLength + 1;
  const capacity = capacityFor(
    currentCapacity,
    required,
    maximumCapacity,
    target.initialCapacity,
  );
  const nextReservation = reserve(capacity);
  const next = new Uint8Array(capacity);
  if (target.storage !== null) {
    next.set(target.storage.bytes.subarray(0, target.length + 1));
    release(target.reservation);
    target.storage.active = false;
  }
  target.storage = { [hostHandle]: true, active: true, bytes: next };
  target.reservation = nextReservation;
  return target;
}

function clamp(value, minimum, maximum) {
  return Math.min(Math.max(value, minimum), maximum);
}

export function create(maximumBytes, firstAllocationBytes) {
  return {
    [hostHandle]: true,
    active: true,
    storage: null,
    reservation: null,
    length: 0,
    maximumLength: clamp(maximumBytes, 0, largestLength),
    initialCapacity: clamp(firstAllocationBytes, 1, largestLength),
  };
}

export function appendByte(builder, byte) {
  const target = active(builder);
  if (target.length >= target.maximumLength) {
    return limitExceeded(target);
  }
  const nextLength = target.length + 1;
  ensure(target, nextLength + 1);
  target.storage.bytes[target.length] = byte;
  target.storage.bytes[nextLength] = 0;
  target.length = nextLength;
  return appended(target);
}

// Callers append many slices of one source (uno:html copies safe runs) and
// interleave them with small chunks (`&amp;`, `\/`); encoding the whole
// source per slice would make that quadratic. Only sources longer than a
// small chunk occupy the cache, so interleaved chunks never evict it.
const cachedSourceMinimum = 256;
let lastSliceSource = null;
let lastSliceBytes = null;

function encodedSource(source) {
  if (source === lastSliceSource) return lastSliceBytes;
  const encoded = encoder.encode(source);
  if (source.length >= cachedSourceMinimum) {
    lastSliceSource = source;
    lastSliceBytes = encoded;
  }
  return encoded;
}

export function appendSlice(builder, source, from, to) {
  const target = active(builder);
  const encoded = encodedSource(source);
  const start = clamp(from, 0, encoded.byteLength);
  const end = clamp(to, start, encoded.byteLength);
  const extra = end - start;
  if (extra > target.maximumLength - target.length) {
    return limitExceeded(target);
  }
  if (extra === 0) return appended(target);
  const nextLength = target.length + extra;
  ensure(target, nextLength + 1);
  target.storage.bytes.set(encoded.subarray(start, end), target.length);
  target.storage.bytes[nextLength] = 0;
  target.length = nextLength;
  return appended(target);
}

export function insert(builder, at, text) {
  const target = active(builder);
  const encoded = encoder.encode(text);
  if (encoded.byteLength > target.maximumLength - target.length) {
    return limitExceeded(target);
  }
  if (encoded.byteLength === 0) return appended(target);
  const nextLength = target.length + encoded.byteLength;
  ensure(target, nextLength + 1);
  const offset = clamp(at, 0, target.length);
  target.storage.bytes.copyWithin(offset + encoded.byteLength, offset, target.length + 1);
  target.storage.bytes.set(encoded, offset);
  target.length = nextLength;
  return appended(target);
}

export function finish(builder) {
  const target = active(builder);
  if (target.length === 0) {
    consume(target);
    return Ok("");
  }
  const result = adoptMallocStorage(
    target.storage,
    target.length,
    target.reservation,
  );
  target.active = false;
  target.storage = null;
  target.reservation = null;
  target.length = 0;
  try {
    return Ok(decoder.decode(result));
  } catch {
    return Err(nullaryCtor("InvalidUtf8"));
  }
}

export function measure(builder) {
  const target = active(builder);
  return shapeCtor("Measured", { builder: target, length: target.length });
}

export function discard(builder) {
  consume(builder);
}
