export function main(): Int {
  let maybe: Option<(value: Int) => Int> = Some((value: Int) => value)
  return maybe == None ? 1 : 0
}
