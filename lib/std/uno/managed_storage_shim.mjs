// Web implementation of uno:managed_storage. Storage values are Uint8Array
// views; reservations are exact, linear logical ownership tokens.
import { ctorTag, panic } from "../../runtime/uno_runtime.mjs";

const hostHandle = Symbol.for("uno.host.handle");

function active(reservation) {
  if (reservation === null || typeof reservation !== "object"
      || reservation.active !== true
      || !Number.isSafeInteger(reservation.bytes)
      || reservation.bytes < 0) {
    panic("managed storage reservation has already been consumed");
  }
  return reservation;
}

export function reserve(bytes) {
  if (!Number.isSafeInteger(bytes) || bytes < 0) {
    panic("managed storage reservation must not be negative");
  }
  return { [hostHandle]: true, active: true, bytes };
}

export function release(reservation) {
  active(reservation).active = false;
}

function ownedStorage(storage) {
  if (storage === null || typeof storage !== "object" || storage.active !== true
      || !(storage.bytes === null || storage.bytes instanceof Uint8Array)) {
    panic("managed storage has already been consumed");
  }
  return storage;
}

export function observe(storage) {
  const owner = ownedStorage(storage);
  return Object.freeze({
    tag: ctorTag(owner.bytes === null ? "NullStorage" : "PresentStorage"),
    storage: owner,
  });
}
