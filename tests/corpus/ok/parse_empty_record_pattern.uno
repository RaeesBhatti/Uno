// R-M2-50: empty record pattern `{}` on a let-LHS parses, but it binds nothing,
// so R-NO-DISCARD rejects it (E0423). Empty *types* / *literals* are banned.
// R-M2-51: expression-position nullary-constructor call `Upper()` parses as Call.
// Domain ADTs (including 2-nullary) are fine as params/locals/returns; Bool returns are E0410.
// Record *types* are banned (R-RECORD-VALUE-ONLY); empty patterns apply to record *values*.
type Mode =
  | Active
  | Idle

function g(): Int {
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

function callNullary(): String {
  let m = Active()

  return h(of: m)
}
