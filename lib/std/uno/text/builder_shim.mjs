// Web implementation of uno:text/builder. The public linear protocol is the
// same as POSIX; JavaScript supplies the mutable backing and final UTF-8 check.
import { panic, shapeCtor } from "../../../runtime/uno_runtime.mjs";
// The portable runtime is always emitted; ./bytes_shim.mjs is emitted only
// when uno:bytes itself is source-implemented, which it is not on web.
import { adoptMallocStorage } from "../../../runtime/std/uno/bytes.web.mjs";
import { release, reserve } from "../ffi/storage_shim.mjs";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const largestLength = Number.MAX_SAFE_INTEGER - 1;
const hostHandle = Symbol.for("uno.host.handle");

function active(builder) {
  if (builder === null || typeof builder !== "object" || builder.active !== true) {
    panic("text builder has already been consumed");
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
  if (required > maximumCapacity) panic("text builder capacity exceeds its declared maximum");
  const capacity = capacityFor(
    currentCapacity,
    required,
    maximumCapacity,
    target.initialCapacity,
  );
  const nextReservation = reserve(capacity);
  let next;
  try {
    next = new Uint8Array(capacity);
  } catch {
    release(nextReservation);
    consume(target);
    panic("text builder allocation failed");
  }
  if (target.storage !== null) {
    next.set(target.storage.bytes.subarray(0, target.length + 1));
    release(target.reservation);
    target.storage.active = false;
  }
  target.storage = { [hostHandle]: true, active: true, bytes: next };
  target.reservation = nextReservation;
  return target;
}

export function create(maximumBytes, firstAllocationBytes) {
  if (!Number.isSafeInteger(maximumBytes) || maximumBytes < 0 || maximumBytes > largestLength) {
    panic("text builder maximum must be between 0 and Int.max - 1");
  }
  if (!Number.isSafeInteger(firstAllocationBytes) || firstAllocationBytes <= 0) {
    panic("text builder initial capacity must be positive");
  }
  return {
    [hostHandle]: true,
    active: true,
    storage: null,
    reservation: null,
    length: 0,
    maximumLength: maximumBytes,
    initialCapacity: firstAllocationBytes,
  };
}

export function appendByte(builder, byte) {
  const target = active(builder);
  if (!Number.isSafeInteger(byte) || byte < 0 || byte > 255) {
    consume(target);
    panic("bounded text byte must be between 0 and 255");
  }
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
  if (!Number.isSafeInteger(from) || !Number.isSafeInteger(to)
      || from < 0 || to < from || to > encoded.byteLength) {
    consume(target);
    panic("bounded text slice is outside the source string");
  }
  const extra = to - from;
  if (extra > target.maximumLength - target.length) {
    return limitExceeded(target);
  }
  if (extra === 0) return appended(target);
  const nextLength = target.length + extra;
  ensure(target, nextLength + 1);
  target.storage.bytes.set(encoded.subarray(from, to), target.length);
  target.storage.bytes[nextLength] = 0;
  target.length = nextLength;
  return appended(target);
}

export function insert(builder, at, text) {
  const target = active(builder);
  if (!Number.isSafeInteger(at) || at < 0 || at > target.length) {
    consume(target);
    panic("compiler text builder insertion outside bounds");
  }
  const encoded = encoder.encode(text);
  if (encoded.byteLength > target.maximumLength - target.length) {
    return limitExceeded(target);
  }
  if (encoded.byteLength === 0) return appended(target);
  const nextLength = target.length + encoded.byteLength;
  ensure(target, nextLength + 1);
  target.storage.bytes.copyWithin(at + encoded.byteLength, at, target.length + 1);
  target.storage.bytes.set(encoded, at);
  target.length = nextLength;
  return appended(target);
}

export function finish(builder) {
  const target = active(builder);
  if (target.length === 0) {
    consume(target);
    return "";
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
    return decoder.decode(result);
  } catch {
    panic("text builder produced invalid UTF-8");
  }
}

export function measure(builder) {
  const target = active(builder);
  return shapeCtor("Measured", { builder: target, length: target.length });
}

export function discard(builder) {
  consume(builder);
}
