// uno:ffi/storage -- cross-target external byte-storage capability.
//
// Storage is an opaque linear host allocation. Reservation is the independent
// linear authority for an exact number of bytes in Uno's managed heap budget.
// `allocate` pairs the two. A consumer that reports exhaustion as a value calls
// literal host malloc after reserving instead. Both keep
// Storage/Reservation/capacity together in a private linear state type.
//
// Neither `reserve` nor `allocate` stops the program because of its argument: a
// negative size is an `Err`. The `Clamped` forms count a negative size as 0, for
// callers whose size cannot be negative.

/// Only compiler memory leaves can produce a live reservation. The private
/// carrier prevents callers from forging the public linear authority.
export type =Reservation = Reservation(private authority: Int)

/// A NULL observation preserves the one allocation owner in either branch.
/// No address is copied out of the observation.
export type =StorageState =
  | NullStorage(storage: =Storage)
  | PresentStorage(storage: =Storage)

/// Why a size cannot be reserved.
export type StorageError = | NegativeSize

/// Storage with the reservation that accounts for exactly its size. Its bytes are
/// not initialized.
export type =ReservedStorage = ReservedStorage(storage: =Storage, reservation: =Reservation)

extern "<stddef.h>" for posix {
  export type "void *" as =Storage {
    null as rawIsNull(of: *Storage): Bool
  }
}

extern "<stdlib.h>" for posix {
  type "size_t" as AllocationSize(value: Int)
  function "malloc" as hostAllocate(capacity: AllocationSize): =Storage
}

extern "rt:compiler/memory" {
  function reserve as rawReserve(bytes: Int): =Reservation
  function release as rawRelease(reservation: =Reservation): void
}

// Adoption never accepts NULL: the runtime reports the failed allocation and
// stops, exactly as when it cannot allocate a managed value itself.
extern "rt:compiler/bytes" {
  function adoptMallocStorage as rejectNullStorage(
    storage: =Storage,
    initializedBytes: Int,
    reservation: =Reservation,
  ): Never
}

function reserveStorage(bytes: Int): =Reservation {
  return rawReserve(bytes: bytes)
}

function allocateStorage(bytes: Int): =ReservedStorage {
  let =reservation = rawReserve(bytes: bytes)
  // C may answer a request for 0 bytes with NULL, which is not exhaustion.
  let capacity = bytes == 0 ? 1 : bytes
  return match observeStorage(storage: hostAllocate(capacity: AllocationSize(value: capacity))) {
    PresentStorage(=storage) => ReservedStorage(storage: storage, reservation: reservation),
    NullStorage(=missing) => rejectNullStorage(storage: missing, initializedBytes: 0, reservation: reservation),
  }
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
extern "./storage_shim.mjs" for web implements {
  reserve as reserveStorage
  allocate as allocateStorage
  release as releaseStorage
  observe as observeStorage
}

/// Charge `bytes` to the managed heap budget. The runtime stops the program when
/// the budget is exhausted, as it does for every managed value.
export function reserve(bytes: Int): Result<=Reservation, StorageError> {
  return bytes < 0 ? Err(NegativeSize) : Ok(reserveStorage(bytes: bytes))
}

/// `reserve`, counting a negative size as 0.
export function reserveClamped(bytes: Int): =Reservation {
  return reserveStorage(bytes: bytes < 0 ? 0 : bytes)
}

/// Reserve `bytes` and allocate them. The runtime stops the program when the
/// budget or the host's memory is exhausted, as it does for every managed value.
export function allocate(bytes: Int): Result<=ReservedStorage, StorageError> {
  return bytes < 0 ? Err(NegativeSize) : Ok(allocateStorage(bytes: bytes))
}

/// `allocate`, counting a negative size as 0.
export function allocateClamped(bytes: Int): =ReservedStorage {
  return allocateStorage(bytes: bytes < 0 ? 0 : bytes)
}

export function release(reservation: =Reservation): void {
  return releaseStorage(reservation: reservation)
}

export function observe(storage: =Storage): =StorageState {
  return observeStorage(storage: storage)
}
