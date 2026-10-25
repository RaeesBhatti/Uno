export type Number = Number(value: Int)
export function choose(number: Number): Int {
  if (number.value == 5) {
    if (number.value == 6) { return 1 }
    return 2
  }
  return 0
}
