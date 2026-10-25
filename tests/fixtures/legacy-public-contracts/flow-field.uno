export type Wrap = Wrap(value: Option<Int>)
export function payload(wrapped: Wrap): Int {
  if (wrapped.value) { return wrapped.value }
  return 0
}
export function main(): Int {
  if (payload(wrapped: Wrap(value: Some(9))) != 9 || payload(wrapped: Wrap(value: None)) != 0) { panic("field path narrowing changed") }
  return 0
}
