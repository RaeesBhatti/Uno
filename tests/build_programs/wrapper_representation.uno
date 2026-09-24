// Native Result/Option wrappers must remain semantically transparent when the
// runtime carries their inner tag inline instead of allocating an UnoBox.

import "uno:list" as list
import "uno:string"

type Failure = Failure(message: String)

function nested(value: Int): Result<Option<Result<Int, Failure>>, Failure> {
  return Ok(Some(Ok(value)))
}

function unwrap(value: Int): Result<Int, Failure> {
  let outer = try nested(value: value)
  return match outer {
    None => Err(Failure(message: "missing nested value")),
    Some(inner) => inner,
  }
}

export function main(): Int {
  if (unwrap(value: 42) != Ok(42)) { return 10 }
  if (inspect(unwrap(value: 42)) != "Ok(42)") { return 11 }
  let values = [1, 2, 3, 4]
  return match list.tail(of: values) {
    None => 12,
    Some(tail) => verifyTail(tail: tail),
  }
}

function verifyTail(tail: List<Int>): Int {
  if (tail != [2, 3, 4]) { return 13 }
  if (list.tail(of: tail) != Some([3, 4])) { return 14 }
  if (wrapped(value: 7) != wrapped(value: 7)) { return 15 }
  if (wrapped(value: 7) == wrapped(value: 8)) { return 16 }
  return 0
}

function wrapped(value: Int): Option<Result<Option<Int>, Failure>> {
  return Some(Ok(Some(value)))
}
