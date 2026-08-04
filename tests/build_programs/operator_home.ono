export type Money = Money(cents: Int)

export function make(cents: Int): Money {
  return Money(cents: cents)
}

export function add(left: Money, right: Money): Result<Money, ArithError> {
  return Ok(Money(cents: match left.cents + right.cents | Ok(value) => value | Err(_) => 0))
}

export function toString(of: Money): String {
  return `Money(${of.cents})`
}
