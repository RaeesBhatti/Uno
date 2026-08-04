import { freeze, Some, None, eq, DICT_TAG } from "../../ono_runtime.mjs";

// Dict representation: nominal wrapper around frozen [key, value] pairs.
// The wrapper prevents ordinary list indexing from swallowing string keys.

function pairsOf(dict) {
  return dict.entries;
}

function makeDict(entries) {
  return freeze({ [DICT_TAG]: true, entries: freeze(entries) });
}

export function from(entries) {
  let out = [];
  for (let i = 0; i < entries.length; i++) {
    const e = entries[i];
    const key = e.key;
    const value = e.value;
    let replaced = false;
    const next = [];
    for (let j = 0; j < out.length; j++) {
      if (eq(out[j][0], key)) {
        next.push(freeze([key, value]));
        replaced = true;
      } else {
        next.push(out[j]);
      }
    }
    if (!replaced) next.push(freeze([key, value]));
    out = next;
  }
  return makeDict(out);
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
      out.push(freeze([key, value]));
      replaced = true;
    } else {
      out.push(pairs[i]);
    }
  }
  if (!replaced) out.push(freeze([key, value]));
  return makeDict(out);
}

/** Project to Entry-shaped records (matches ono:dict toList). */
export function toList(dict) {
  const pairs = pairsOf(dict);
  const out = [];
  for (let i = 0; i < pairs.length; i++) {
    out.push(freeze({ key: pairs[i][0], value: pairs[i][1] }));
  }
  return freeze(out);
}
