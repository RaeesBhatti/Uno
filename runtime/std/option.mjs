import { Some, None } from "../ono_runtime.mjs";

export function map(of, transform) {
  if (of.tag === "None") return None;
  return Some(transform(of.value));
}

export function unwrapOr(of, defaultValue) {
  if (of.tag === "None") return defaultValue;
  return of.value;
}

export function isSome(of) {
  return of.tag === "Some";
}
