export type Wrap = Wrap(value: Option<Int>)
export function payload(wrapped: Wrap): Int {
  return wrapped.value
}
