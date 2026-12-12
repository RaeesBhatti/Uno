type Amount =
  | Amount(value: Int)

type Weight =
  | Weight(value: Int)

function add(left: Amount, right: Amount): Result<Amount, ArithError> {
  return left.value == right.value ? "same" : "different"
}

function add(left: Weight, right: Weight): String {
  return left.value == right.value ? "same" : "different"
}

export function main(): Int {
  return 0
}
