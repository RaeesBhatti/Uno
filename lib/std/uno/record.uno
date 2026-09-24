// uno:record — dynamic key access on language records (R-RECORD-INDEX).
//
// Static fields stay `r.port`. Dynamic membership / lookup use runtime keys:
//
//   record.has(record: r, key: "port")  // Bool
//   record.get(record: r, key: k)       // Option<V> (all fields must share type V)
//   r[k]                                // sugar for get
//
// Keys: String or any integer-family type (Int, UInt, U8…I32). Integers are
// stringified for property lookup (JS object keys are strings).
// Heterogeneous field *values*: `has` ok; `get` / index require one value type
// (otherwise use `uno:dict`).

extern "./record_shim.mjs" {
  function has as rawHas<R, K>(record: R, key: K): Bool
  function get as rawGet<R, V, K>(record: R, key: K): Option<V>
}

/// Whether `key` names an own field of `record`.
export function has<R, K>(record: R, key: K): Bool {
  return rawHas(record, key)
}

/// Value at field name `key`, or `None` if missing.
/// Typechecks only when `record` is a record and every field has type `V`.
export function get<R, V, K>(record: R, key: K): Option<V> {
  return rawGet(record, key)
}
