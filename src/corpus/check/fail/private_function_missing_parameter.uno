// E0311: declared function parameters do not infer types from later calls.
function identity(value) { return value }
export function wrong(seed: Int): String {
  seed
  return identity(value: 7)
}
