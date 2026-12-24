export function duplicateStringKey(unused: Int): Int {
  let values = { "same": unused, "same": 2 }
  return inspect(values) == "" ? 1 : 0
}
