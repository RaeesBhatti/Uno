// E0311: a stored lambda cannot infer its parameter from a future invocation.
export function wrong(): String {
  let identity = (value) => value
  return identity(value: 7)
}
