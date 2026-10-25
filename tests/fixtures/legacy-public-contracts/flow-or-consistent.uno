export type Choice = First(Int) | Second(Int) | Third
export function select(value: Choice): Int {
  return match value { First(amount) | Second(amount) => amount, Third => 0 }
}
export function main(): Int {
  if (select(value: First(3)) != 3 || select(value: Second(4)) != 4 || select(value: Third) != 0) { panic("or-pattern binding changed") }
  return 0
}
