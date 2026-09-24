// uno:set — immutable sets.

import "uno:list"

/// Set of unique values of type `T`.
/// Representation is private: use `from` / `insert` / `find` / `toList`.
export type Set<T> = Set(private items: List<T>)

/// Build a set from a list. Duplicates are dropped (membership uses `==`).
/// Empty set: `from(items: [])`.
export function from<T>(items: List<T>): Set<T> {
  return foldInsert(items, into: Set(items: []))
}

export function insert<T>(set: Set<T>, item: T): Set<T> {
  // Presence via Option `toBool` (R-TOBOOL).
  if (list.find(in: set.items, item)) {
    return set
  }

  return Set(items: list.prepend(item, onto: set.items))
}

export function find<T>(set: Set<T>, item: T): Option<T> {
  return list.find(in: set.items, item)
}

/// Project to a list (loses set identity). Prefer staying in `Set` when possible.
export function toList<T>(set: Set<T>): List<T> {
  return set.items
}

function foldInsert<T>(items: List<T>, into: Set<T>): Set<T> {
  return match items {
    [] => into,
    [x, ...rest] => foldInsert(items: rest, into: insert(set: into, item: x)),
  }
}
