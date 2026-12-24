// E0311: declared function parameters do not infer types from later calls.
function identity(value) { return value }
export function wrong(): String {
  return identity(value: 7)
}
