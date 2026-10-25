type Failure = | Failure
function outcome(value: Int): Result<Int, Failure> {
  if (value < 0) { return Err(Failure) }
  return Ok(value)
}
export function nested(value: Int): Result<Int, Failure> {
  return Ok(try outcome(value: value))
}
export function main(): Int {
  if (!match nested(value: 7) { Ok(7) => true, _ => false }) { panic("propagation success changed") }
  if (!match nested(value: -1) { Err(Failure) => true, _ => false }) { panic("propagation error changed") }
  return 0
}
