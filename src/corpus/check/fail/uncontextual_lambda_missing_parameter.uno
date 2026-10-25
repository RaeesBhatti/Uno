// E0311: a stored lambda cannot infer its parameter from a future invocation.
export function wrong(seed: Int): String {
  seed
  let identity = (value) => value
  return identity(value: 7)
}
