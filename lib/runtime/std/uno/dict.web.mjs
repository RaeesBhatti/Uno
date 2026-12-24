import { freeze, Some, None, Ok, Err, eq, nullaryCtor, shapeCtor, DICT_TAG, list } from "../../uno_runtime.mjs";
import { Keep } from "./core.web.mjs";

const DICT_CHANGE = Symbol("uno.Dict.change");

// Dict representation: nominal wrapper around frozen [key, value] pairs.
// The wrapper prevents ordinary list indexing from swallowing string keys.

function pairsOf(dict) {
  return dict.entries;
}

function makeDict(entries, change = null) {
  const dict = { [DICT_TAG]: true, entries: freeze(entries) };
  // A delta identifies a predecessor; it does not own its collection history.
  const delta = change === null ? null : { ...change, base: new WeakRef(change.base) };
  Object.defineProperty(dict, DICT_CHANGE, { value: delta, enumerable: false });
  return freeze(dict);
}

/** Public single-constructor shape declared by uno:dict. */
export function Entry(key, value) {
  return shapeCtor("Entry", { key, value });
}

export const DuplicateKey = nullaryCtor("DuplicateKey");

export function empty() {
  return makeDict([]);
}

export function from(entries) {
  let out = [];
  for (const e of entries) {
    const key = e.key;
    const value = e.value;
    for (let j = 0; j < out.length; j++) {
      if (eq(out[j][0], key)) {
        return Err(DuplicateKey);
      }
    }
    out.push(freeze([key, value]));
  }
  return Ok(makeDict(out));
}

/** A dict literal: the checker has already rejected repeated keys. */
export function literal(pairs) {
  return makeDict(pairs.map((pair) => freeze(pair)));
}

export function get(of, key) {
  const pairs = pairsOf(of);
  for (let i = 0; i < pairs.length; i++) {
    if (eq(pairs[i][0], key)) return Some(pairs[i][1]);
  }
  return None;
}

export function insert(of, key, value) {
  const pairs = pairsOf(of);
  const out = [];
  let replaced = false;
  for (let i = 0; i < pairs.length; i++) {
    if (eq(pairs[i][0], key)) {
      if (eq(pairs[i][1], value)) return of;
      out.push(freeze([key, value]));
      replaced = true;
    } else {
      out.push(pairs[i]);
    }
  }
  if (!replaced) out.push(freeze([key, value]));
  return makeDict(out, {
    base: of,
    kind: replaced ? "replace" : "append",
    key,
    value,
  });
}

export function remove(dict, key) {
  const pairs = pairsOf(dict);
  const out = [];
  let removed = false;
  for (let i = 0; i < pairs.length; i++) {
    if (!removed && eq(pairs[i][0], key)) {
      removed = true;
    } else {
      out.push(pairs[i]);
    }
  }
  if (!removed) return dict;
  return makeDict(out, { base: dict, kind: "remove", key });
}

export function map(over, transform) {
  const pairs = pairsOf(over);
  const out = new Array(pairs.length);
  for (let i = 0; i < pairs.length; i++) {
    out[i] = freeze([pairs[i][0], transform(pairs[i][0], pairs[i][1])]);
  }
  return makeDict(out, { base: over, kind: "reset" });
}

export function has(dict, key) {
  const pairs = pairsOf(dict);
  for (let i = 0; i < pairs.length; i++) {
    if (eq(pairs[i][0], key)) return true;
  }
  return false;
}

export function length(of) {
  return Ok(pairsOf(of).length);
}

export function filter(over, where) {
  const pairs = pairsOf(over);
  const out = [];
  for (let i = 0; i < pairs.length; i++) {
    if (where(pairs[i][1]) === Keep) out.push(pairs[i]);
  }
  if (out.length === pairs.length) return over;
  return makeDict(out, { base: over, kind: "filter" });
}

/** Private host optimization: valid only for a direct immutable successor. */
export function changeSince(after, before) {
  if (!after || after[DICT_CHANGE] == null || after[DICT_CHANGE].base.deref() !== before) return null;
  return { ...after[DICT_CHANGE], base: before };
}

/** Project to Entry-shaped records (matches uno:dict toList). */
export function toList(dict) {
  const pairs = pairsOf(dict);
  const out = [];
  for (let i = 0; i < pairs.length; i++) {
    out.push(Entry(pairs[i][0], pairs[i][1]));
  }
  return list(out);
}
