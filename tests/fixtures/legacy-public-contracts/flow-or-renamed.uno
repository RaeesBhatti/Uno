export type Choice = First(Int) | Second(Int) | Third
export function select(value: Choice): Int {
  return match value { First(left) | Second(right) => 0, Third => 1 }
}
