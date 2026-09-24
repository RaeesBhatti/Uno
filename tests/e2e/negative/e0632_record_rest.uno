// Anonymous records cannot be used as types (R-RECORD-VALUE-ONLY).
function getX(of: { x: Int, y: Int }): Int {
  return of.x
}
