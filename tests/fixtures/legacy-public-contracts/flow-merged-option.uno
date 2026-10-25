export function payload(value: Option<Int>): Int {
  if (value) { inspect(value) }
  return value
}
