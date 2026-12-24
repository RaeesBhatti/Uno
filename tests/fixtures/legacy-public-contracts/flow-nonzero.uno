export function divide(divisor: Int): Result<Int, ArithError> {
  if (divisor == 0) { return Err(DivisionByZero) }
  return Ok(try 1 / divisor)
}
export function main(): Int {
  if (!match divide(divisor: 1) { Ok(1) => true, _ => false }) { return 1 }
  if (!match divide(divisor: 0) { Err(DivisionByZero) => true, _ => false }) { return 1 }
  return 0
}
