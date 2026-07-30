import { Some, None, isNone, isSome } from "../../ono_runtime.mjs";

export function map(of, transform) {
  if (isNone(of)) return None;
  return Some(transform(of.value));
}

/** R-TOBOOL: Some → true, None → false. */
export function toBool(of) {
  return isSome(of);
}
