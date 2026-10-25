// browser reactive — transactional immutable state with path-precise projections.
//
// A Store owns one complete immutable Uno value. Replacing that value is one
// atomic transaction. Signals are read-only projections; the host records the
// exact fields read by each projection and only reevaluates it when an
// intersecting path changes.

/// Atomic state root. Its constructor is private so host handles cannot be
/// forged by application code.
export type Store<T> = Store(private handle: String)

/// Read-only projected value. Writes happen only by replacing its Store.
export type Signal<T> = Signal(private handle: String)

extern "./reactive_shim.mjs" {
  function createStore as rawCreate<T>(initial: T): Store<T>
  function snapshotStore as rawSnapshot<T>(of: Store<T>): T
  function selectStore as rawSelect<T, U>(from: Store<T>, project: (value: T) => U): Signal<U>
  function currentSignal as rawCurrent<T>(of: Signal<T>): T
  function replaceStore as rawReplace<T>(store: Store<T>, value: T): void
  function transitionStore as rawTransition<T, Msg>(
    store: Store<T>,
    message: Msg,
    update: (state: T, message: Msg) => T,
  ): void
}

export function store<T>(initial: T): Store<T> {
  return rawCreate(initial)
}

export function snapshot<T>(of: Store<T>): T {
  return rawSnapshot(of)
}

/// Create a dynamically tracked projection. `project` receives a read-only
/// snapshot proxy; its actual field reads become the signal's dependencies.
export function select<T, U>(from: Store<T>, project: (value: T) => U): Signal<U> {
  return rawSelect(from, project)
}

export function current<T>(of: Signal<T>): T {
  return rawCurrent(of)
}

/// Atomically replace the complete state value. Equality cutoffs suppress
/// notification when no observable structural path changed.
export function replace<T>(in: Store<T>, value: T): void {
  rawReplace(store: in, value: value)
  return void
}

/// Run a pure update and atomically publish its result.
export function transition<T, Msg>(
  in: Store<T>,
  message: Msg,
  update: (state: T, message: Msg) => T,
): void {
  rawTransition(store: in, message: message, update: update)
  return void
}
