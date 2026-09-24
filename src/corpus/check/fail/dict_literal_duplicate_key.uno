export function duplicateStringKey(unused: Int): Int {
  let values = { "same": unused, "same": 2 }
  inspect(values)

  return 0
}
