export function divide(divisor: Int): Result<Int, ArithError> {
  return if (divisor == 0) { produce 1 / divisor } else { produce Ok(0) }
}
