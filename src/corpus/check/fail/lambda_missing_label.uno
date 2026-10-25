// E0711: an inferred lambda keeps its source parameter label.
export function main(): Int {
  let identity = (value: Int) => value
  return identity(42)
}
