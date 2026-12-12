type Money =
  | Money(cents: Int)

function applyAll(fs: List<() => Int>): Int {
  return match fs | [g, ..._] => g() | [] => 0
}

function add(left: Money, right: Money): Int {
  return left.cents == right.cents ? 0 : applyAll(fs: [() => later])
}

let total = Money(cents: 1) + Money(cents: 2)

let later = 47

export function main(): Int {
  return total
}
