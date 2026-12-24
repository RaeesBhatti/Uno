function pick(yes: Int, no: Int): Int {
  let a = yes > 0
  let b = yes > 0
  let c = no > 0
  let d = no > 0
  let e = yes > 0
  return ((a ? b : c) ? d : e) ? 1 : 0
}
export function main(): Int { return pick(yes: 1, no: 0) }
