// uno:dict — immutable insertion-ordered dictionaries.

import "uno:list"
import { type Filter, Keep, Drop } from "uno:core"

/// One key/value pair for `from` / construction helpers.
/// Forging entries does not open the dict: `Dict`'s representation is private.
export type Entry<K, V> = Entry(key: K, value: V)

/// Insertion-ordered map from keys of type `K` to values of type `V`.
///
/// Order is part of the value: inserting a new key appends it, while replacing
/// an existing key preserves its position. This deterministic contract makes a
/// Dict suitable as the identity-bearing collection for repeated UI.
/// Representation is private: use the operations in this module.
export type Dict<K, V> = Dict(private entries: List<Entry<K, V>>)

/// Build a dict from entries. Duplicate keys are rejected loudly: allowing one
/// entry to silently win would make collection identity depend on input order.
/// Empty dict: `from(entries: [])`.
export function from<K, V>(entries: List<Entry<K, V>>): Dict<K, V> {
  return foldUnique(entries, into: Dict(entries: []))
}

export function get<K, V>(dict: Dict<K, V>, key: K): Option<V> {
  return getIn(entries: dict.entries, key)
}

function getIn<K, V>(entries: List<Entry<K, V>>, key: K): Option<V> {
  return match entries {
    [] => None,
    [e, ...rest] => e.key == key ? Some(e.value) : getIn(entries: rest, key),
  }
}

/// Insert or replace `key`.
export function insert<K, V>(dict: Dict<K, V>, key: K, value: V): Dict<K, V> {
  let replaced = replaceKey(entries: dict.entries, key: key, value: value)
  return if (replaced.found) {
    produce Dict(entries: replaced.entries)
  } else {
    produce Dict(entries: list.append(item: Entry(key, value), onto: dict.entries))
  }
}

/// Remove `key` while preserving the order of every remaining entry.
export function remove<K, V>(dict: Dict<K, V>, key: K): Dict<K, V> {
  return Dict(entries: removeKey(entries: dict.entries, key: key))
}

function removeKey<K, V>(entries: List<Entry<K, V>>, key: K): List<Entry<K, V>> {
  return match entries {
    [] => [],
    [entry, ...rest] => if (entry.key == key) {
      produce rest
    } else {
      produce list.prepend(
        item: entry,
        onto: removeKey(entries: rest, key: key),
      )
    },
  }
}

type Replace<K, V> = Replace(found: Bool, entries: List<Entry<K, V>>)

function replaceKey<K, V>(entries: List<Entry<K, V>>, key: K, value: V): Replace<K, V> {
  return match entries {
    [] => Replace(found: false, entries: []),
    [e, ...rest] => {
      if (e.key == key) {
        produce Replace(
          found: true,
          entries: list.prepend(item: Entry(key, value), onto: rest),
        )
      }

      let replaced = replaceKey(entries: rest, key: key, value: value)
      produce Replace(
        found: replaced.found,
        entries: list.prepend(item: e, onto: replaced.entries),
      )
    },
  }
}

/// Transform values while preserving every key and its position.
export function map<K, V, U>(
  over: Dict<K, V>,
  transform: (key: K, value: V) => U,
): Dict<K, U> {
  return Dict(entries: mapEntries(entries: over.entries, transform: transform))
}

function mapEntries<K, V, U>(
  entries: List<Entry<K, V>>,
  transform: (key: K, value: V) => U,
): List<Entry<K, U>> {
  return match entries {
    [] => [],
    [e, ...rest] => list.prepend(
      item: Entry(key: e.key, value: transform(key: e.key, value: e.value)),
      onto: mapEntries(entries: rest, transform: transform),
    ),
  }
}

export function has<K, V>(dict: Dict<K, V>, key: K): Bool {
  return match get(dict: dict, key: key) {
    Some(_) => true,
    None => false,
  }
}

export function length<K, V>(of: Dict<K, V>): Result<Int, ArithError> {
  return list.length(of: of.entries)
}

/// Keep entries selected by `where`, retaining their original keys and order.
export function filter<K, V>(
  over: Dict<K, V>,
  where: (value: V) => Filter,
): Dict<K, V> {
  return Dict(entries: filterEntries(entries: over.entries, where: where))
}

function filterEntries<K, V>(
  entries: List<Entry<K, V>>,
  where: (value: V) => Filter,
): List<Entry<K, V>> {
  return match entries {
    [] => [],
    [e, ...rest] => match where(value: e.value) {
      Keep => list.prepend(
        item: e,
        onto: filterEntries(entries: rest, where: where),
      ),
      Drop => filterEntries(entries: rest, where: where),
    },
  }
}

/// Project to an entry list (loses dict identity). Prefer staying in `Dict` when possible.
export function toList<K, V>(dict: Dict<K, V>): List<Entry<K, V>> {
  return dict.entries
}

function foldUnique<K, V>(entries: List<Entry<K, V>>, into: Dict<K, V>): Dict<K, V> {
  return match entries {
    [] => into,
    [e, ...rest] => {
      if (has(dict: into, key: e.key)) {
        panic("dict.from: duplicate key")
      }

      produce foldUnique(
        entries: rest,
        into: insert(dict: into, key: e.key, value: e.value),
      )
    },
  }
}
