type Failure = | Failure
function outcome(value: Int): Result<Int, Failure> {
  if (value < 0) { return Err(Failure) }
  return Ok(value)
}
export function bound(value: Int): Result<Int, Failure> {
  let result = try outcome(value: value)
  return Ok(result)
}
export function main(): Int {
  if (!match bound(value: 7) { Ok(7) => true, _ => false }) { panic("propagation success changed") }
  if (!match bound(value: -1) { Err(Failure) => true, _ => false }) { panic("propagation error changed") }
  return 0
}
