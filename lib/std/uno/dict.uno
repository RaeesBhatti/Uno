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

/// Why `from` could not build a dict.
export type DictError = | DuplicateKey

/// The dict with no entries.
export function empty<K, V>(): Dict<K, V> {
  return Dict(entries: [])
}

/// Build a dict from entries. A repeated key is an error: letting one entry win
/// would make collection identity depend on input order.
export function from<K, V>(entries: List<Entry<K, V>>): Result<Dict<K, V>, DictError> {
  return foldUnique(entries, into: empty())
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
  return if (has(dict, key)) {
    produce Dict(entries: replaceKey(entries: dict.entries, key, value))
  } else {
    produce Dict(entries: list.append(item: Entry(key, value), onto: dict.entries))
  }
}

/// Remove `key` while preserving the order of every remaining entry.
export function remove<K, V>(dict: Dict<K, V>, key: K): Dict<K, V> {
  return Dict(entries: has(dict, key) ? removeKey(entries: dict.entries, key) : dict.entries)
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

function replaceKey<K, V>(entries: List<Entry<K, V>>, key: K, value: V): List<Entry<K, V>> {
  return match entries {
    [] => [],
    [e, ...rest] => e.key == key
      ? list.prepend(item: Entry(key, value), onto: rest)
      : list.prepend(item: e, onto: replaceKey(entries: rest, key, value)),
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

function foldUnique<K, V>(entries: List<Entry<K, V>>, into: Dict<K, V>): Result<Dict<K, V>, DictError> {
  return match entries {
    [] => Ok(into),
    [e, ...rest] => if (has(dict: into, key: e.key)) {
      produce Err(DuplicateKey)
    } else {
      produce foldUnique(
        entries: rest,
        into: insert(dict: into, key: e.key, value: e.value),
      )
    },
  }
}

// POSIX walks the same entry list directly. `from` checks its keys through a
// hash table, and an update copies the list at most once.
extern "rt:uno/dict" for posix implements {
  fromChecked as from
  get as get
  has as has
  insert as insert
  remove as remove
}
