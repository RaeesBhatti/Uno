// E0401: the `plus` parameter shadows the same-file function, so the call is a
// call of an ADT value (toolchain request R3); it once type-checked and crashed.
type Rounding =
  | Up
  | Down

function plus(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => 0
}

function bump(at: Int, plus: Rounding): Int {
  return plus == Up ? plus(left: at, right: 2) : at
}

export function main(): Int {
  return bump(at: 1, plus: Up)
}
