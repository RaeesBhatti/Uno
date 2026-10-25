export function main(): Int {
  let identity = (value: Int) => value
  return ((result: Int) => result)(result: identity(value: 0))
}
