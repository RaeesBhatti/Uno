export type Wrap = Wrap(value: Option<Int>)
export function run(wrapped: Wrap): Int {
  if (wrapped.value) {
    let wrapped = Wrap(value: None)
    return wrapped.value
  }
  return 0
}
