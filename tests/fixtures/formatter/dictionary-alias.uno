type Entry = Entry(key: String, value: Int)
function from(entries: List<Entry>): Int {
  return entries == [] ? 1 : 0
}
export function main(): Int {
  let dict = { from: from }
  return dict.from(entries: [Entry(key: "key", value: 1)])
}
