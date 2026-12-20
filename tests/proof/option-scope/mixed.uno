import { None, Some } from "file:./tags.uno"

export function nothing(): Option<Int> {
  return None
}

export function isNone(o: Option<Int>): Int {
  return match o | None => 1 | Some(_) => 0
}
