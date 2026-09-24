// R-M2-50: empty record pattern `{}` in match arms and let-LHS
// (matches any record; empty *types* / empty *literals* are banned).
// R-M2-51: expression-position nullary-constructor call `Upper()` parses as Call.
// Domain ADTs (including 2-nullary) are fine as params/locals/returns; Bool returns are E0410.
// Record *types* are banned (R-RECORD-VALUE-ONLY); empty patterns apply to record *values*.
type Mode =
  | Active
  | Idle

function g(unused: Int): Int {
  unused
  let r = { x: 1 }
  let {} = r

  return 1
}

function h(of: Mode): String {
  return match of {
    Active => "active",
    Idle => "idle",
  }
}

function callNullary(unused: Int): String {
  unused
  let m = Active()

  return h(of: m)
}
