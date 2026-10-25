export function main(): Int {
  let identity: (Int) => Int = (value) => value
  return identity(value: 7)
}
