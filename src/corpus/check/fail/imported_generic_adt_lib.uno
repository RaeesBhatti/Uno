export type Step<T> =
  | Value(T)
  | Failed(String)

export function load(): Step<Int> {
  return Value(1)
}
