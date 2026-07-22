import { Some, None } from "../ono_runtime.mjs";

// R-NO-PROP: range checks return Option (Some keeps the value).
export function intInRange(of, min, max) {
  if (of >= min && of <= max) return Some(of);
  return None;
}

export function uintInRange(of, min, max) {
  if (of >= min && of <= max) return Some(of);
  return None;
}
