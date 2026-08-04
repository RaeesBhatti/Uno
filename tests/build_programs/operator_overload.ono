export type Money = Money(cents: Int)

type Pocket = Empty | Pocket(Money)

export function add(left: Money, right: Money): Result<Money, ArithError> {
  return Ok(Money(cents: match left.cents + right.cents | Ok(value) => value | Err(_) => 0))
}

export function add(left: Money, right: Int): Result<Money, ArithError> {
  return Ok(Money(cents: match left.cents + right | Ok(value) => value | Err(_) => 0))
}

export function eq(left: Money, right: Money): Bool {
  return left.cents == right.cents
}

export function neg(of: Money): Result<Money, ArithError> {
  return Ok(of)
}

function pocket(of: Money): Pocket {
  return Pocket(of)
}

export function main(): Int {
  let one = Money(cents: 20)
  let two = Money(cents: 21)
  let sum = match one + two | Ok(value) => value.cents | Err(_) => 0
  let plusOne = match one + 1 | Ok(value) => value.cents | Err(_) => 0
  let directSum = match add(left: one, right: two) | Ok(value) => value.cents | Err(_) => 0
  let negated = match -one | Ok(value) => value.cents | Err(_) => 0
  let boundSum = match pocket(of: one) {
    Pocket(value) => match value + two {
      Ok(total) => total.cents,
      Err(_) => 0,
    },
    Empty => 0,
  }
  if (sum == 41 && plusOne == 21 && directSum == 41
    && negated == 20 && boundSum == 41 && one != two) {
    return 0
  } else {
    return 1
  }
}
