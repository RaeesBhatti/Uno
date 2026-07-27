import { Some, None } from "../../ono_runtime.mjs";

export function map(of, transform) {
  if (of.tag === "None") return None;
  return Some(transform(of.value));
}

/** R-TOBOOL: Some → true, None → false. */
export function toBool(of) {
  return of && of.tag === "Some";
}
