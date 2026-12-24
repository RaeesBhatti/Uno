import "uno:log"

type TestFailure = TestFailure(message: String)

export type Wrap = Wrap(value: Option<Int>)
export type Envelope = Envelope(wrapped: Wrap)
export function conjunction(value: Option<Int>): Int {
  if (value && value > 0) { return value }
  return 0
}
export function disjunction(value: Option<Int>): Int {
  if (!value || value == 0) { return 0 }
  return value
}
export function nested(value: Option<Option<Int>>): Int {
  if (value) { if (value) { return value } }
  return 0
}
export function fields(envelope: Envelope): Int {
  if (envelope.wrapped.value == None) { return 0 }
  let amount = envelope.wrapped.value
  return amount
}
export function ternary(value: Option<Int>): Int {
  return value ? value : 0
}
export function produced(value: Option<Int>): Int {
  let amount = if (value) { produce value } else { produce 0 }
  return amount
}
export function result(value: Result<Int, String>): Int {
  return match value { Ok(_) => value, Err(_) => 0 }
}
export function closure(value: Option<Int>): Int {
  if (value) {
    let use = (extra: Int) => match value + extra { Ok(sum) => sum, Err(_) => 0 }
    return use(extra: 1)
  }
  return 0
}
function checks(): Result<Int, TestFailure> {
  if (conjunction(value: Some(7)) != 7 || conjunction(value: None) != 0) { try Err(TestFailure(message: "conjunction payload")) }
  if (disjunction(value: Some(8)) != 8 || disjunction(value: None) != 0) { try Err(TestFailure(message: "disjunction payload")) }
  if (nested(value: Some(Some(9))) != 9 || nested(value: Some(None)) != 0) { try Err(TestFailure(message: "nested payload")) }
  if (fields(envelope: Envelope(wrapped: Wrap(value: Some(10)))) != 10 || fields(envelope: Envelope(wrapped: Wrap(value: None))) != 0) { try Err(TestFailure(message: "field path payload")) }
  if (ternary(value: Some(11)) != 11 || ternary(value: None) != 0) { try Err(TestFailure(message: "ternary payload")) }
  if (produced(value: Some(12)) != 12 || produced(value: None) != 0) { try Err(TestFailure(message: "produce payload")) }
  if (result(value: Ok(13)) != 13 || result(value: Err("absent")) != 0) { try Err(TestFailure(message: "match payload")) }
  if (closure(value: Some(14)) != 15 || closure(value: None) != 0) { try Err(TestFailure(message: "captured payload")) }
  return Ok(0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
