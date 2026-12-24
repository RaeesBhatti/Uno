// Web implementation of uno:ffi/storage. Storage values are Uint8Array
// views; reservations are exact, linear logical ownership tokens.
import { runtimeTrap, shapeCtor } from "../../../runtime/uno_runtime.mjs";

const hostHandle = Symbol.for("uno.host.handle");

function active(reservation) {
  if (reservation === null || typeof reservation !== "object"
      || reservation.active !== true
      || !Number.isSafeInteger(reservation.bytes)
      || reservation.bytes < 0) {
    runtimeTrap("managed storage reservation has already been consumed");
  }
  return reservation;
}

export function reserve(bytes) {
  if (!Number.isSafeInteger(bytes) || bytes < 0) {
    runtimeTrap("managed storage reservation must not be negative");
  }
  return { [hostHandle]: true, active: true, bytes };
}

export function allocate(bytes) {
  const reservation = reserve(bytes);
  const storage = { [hostHandle]: true, active: true, bytes: new Uint8Array(bytes) };
  return shapeCtor("ReservedStorage", { storage, reservation });
}

export function release(reservation) {
  active(reservation).active = false;
}

function ownedStorage(storage) {
  if (storage === null || typeof storage !== "object" || storage.active !== true
      || !(storage.bytes === null || storage.bytes instanceof Uint8Array)) {
    runtimeTrap("managed storage has already been consumed");
  }
  return storage;
}

export function observe(storage) {
  const owner = ownedStorage(storage);
  return shapeCtor(owner.bytes === null ? "NullStorage" : "PresentStorage", { storage: owner });
}
