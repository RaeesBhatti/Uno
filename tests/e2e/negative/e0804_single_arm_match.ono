// R-MATCH-MULTI-ARM: single-arm match is pure unpack, not a branch.
type Entry = Entry(key: String, value: Int)

function f(e: Entry): String {
  return match e {
    Entry(key: k, value: v) => k,
  }
}
