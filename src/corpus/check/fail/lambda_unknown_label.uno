// E0713: inferred lambda argument labels must match its source protocol.
export function main(): Int {
  let identity = (value: Int) => value
  return identity(other: 42)
}
