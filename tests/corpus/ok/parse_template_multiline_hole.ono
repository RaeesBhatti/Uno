// R-M2-37 / §1.5: template holes are Skip contexts — newlines inside a
// hole (including after the hole expr, before `}`/middle/tail) must not
// surface as E0011 when the terminator is checked.
let x = `a${match 1 + 2 {
  Ok(n) => n,
  Err(e) => {
    e
    produce 0
  },
}}b`

export function main(): Int {
  x
  return 0
}
