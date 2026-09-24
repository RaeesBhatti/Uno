// uno:managed_storage -- cross-target external byte-storage capability.
//
// Storage is an opaque linear host allocation. Reservation is the independent
// linear authority for an exact number of bytes in Uno's managed heap budget.
// This module does not allocate storage: each consumer calls literal host
// malloc after reserving and keeps Storage/Reservation/capacity together in a
// private linear state type.

/// Only compiler memory leaves can produce a live reservation. The private
/// carrier prevents callers from forging the public linear authority.
export type =Reservation = Reservation(private authority: Int)

/// A NULL observation preserves the one allocation owner in either branch.
/// No address is copied out of the observation.
export type =StorageState =
  | NullStorage(storage: =Storage)
  | PresentStorage(storage: =Storage)

extern "<stddef.h>" for posix {
  export type "void *" as =Storage {
    null as rawIsNull(of: *Storage): Bool
  }
}

extern "rt:compiler/memory" {
  function reserve as rawReserve(bytes: Int): =Reservation
  function release as rawRelease(reservation: =Reservation): void
}

function reserveStorage(bytes: Int): =Reservation {
  if (bytes < 0) {
    return panic("managed storage reservation must not be negative")
  }
  return rawReserve(bytes: bytes)
}

function releaseStorage(reservation: =Reservation): void {
  rawRelease(reservation: reservation)
  return void
}

function observeStorage(storage: =Storage): =StorageState {
  return if (rawIsNull(of: *storage)) {
    produce NullStorage(storage: storage)
  } else {
    produce PresentStorage(storage: storage)
  }
}

// Web uses Uint8Array storage and the same active, exact-capacity reservation
// protocol. No operation is an unreachable stub.
extern "./managed_storage_shim.mjs" for web implements {
  reserve as reserveStorage
  release as releaseStorage
  observe as observeStorage
}

export function reserve(bytes: Int): =Reservation {
  return reserveStorage(bytes: bytes)
}

export function release(reservation: =Reservation): void {
  return releaseStorage(reservation: reservation)
}

export function observe(storage: =Storage): =StorageState {
  return observeStorage(storage: storage)
}
