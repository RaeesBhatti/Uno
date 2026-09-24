// R-PRODUCE B1: statement-if is transparent — produce must match the arm type.
// Comment inhibits R-FMT-COND-ARM rewrite so the statement-if shape is preserved.
function bad(x: Int): Int {
  return match x {
    n => {
      if (n < 0) {
        produce "no"
      }

      // false path still yields the arm value
      produce n
    },
  }
}
