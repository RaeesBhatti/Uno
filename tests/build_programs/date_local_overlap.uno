// Run with TZ=America/New_York. A repeated local time is the earlier of its two
// instants and a skipped one is read with the offset before the skip, whatever
// was converted before: a C library picks by the rule it used last.

import "uno:log"
import "uno:time/date" as date
import { Components } from "uno:time/date"

type Case = Case(name: String, month: Int, day: Int, hour: Int, minute: Int, ms: Int)

let cases: List<Case> = [
  Case(name: "winter", month: 0, day: 1, hour: 0, minute: 30, ms: 1704087000000),
  Case(name: "repeated after winter", month: 10, day: 3, hour: 1, minute: 30, ms: 1730611800000),
  Case(name: "summer", month: 6, day: 1, hour: 0, minute: 30, ms: 1719808200000),
  Case(name: "repeated after summer", month: 10, day: 3, hour: 1, minute: 30, ms: 1730611800000),
  Case(name: "before the repeated hour", month: 10, day: 3, hour: 0, minute: 59, ms: 1730609940000),
  Case(name: "after the repeated hour", month: 10, day: 3, hour: 2, minute: 0, ms: 1730617200000),
  Case(name: "skipped after summer", month: 2, day: 10, hour: 2, minute: 30, ms: 1710055800000),
  Case(name: "winter again", month: 0, day: 1, hour: 0, minute: 30, ms: 1704087000000),
  Case(name: "skipped after winter", month: 2, day: 10, hour: 2, minute: 30, ms: 1710055800000),
  Case(name: "before the skipped hour", month: 2, day: 10, hour: 1, minute: 59, ms: 1710053940000),
  Case(name: "after the skipped hour", month: 2, day: 10, hour: 3, minute: 0, ms: 1710054000000),
]

function failures(remaining: List<Case>): Int {
  return match remaining {
    [] => 0,
    [Case(name, month, day, hour, minute, ms), ...rest] => {
      let actual = date.fromLocal(parts: Components(year: 2024, month: month, day: day, hour: hour, minute: minute, second: 0, millisecond: 0))
      if (actual != date.fromTime(ms: ms)) {
        log.error(message: "FAIL " + name + ": " + inspect(actual))
      }
      let others = failures(remaining: rest)
      produce actual == date.fromTime(ms: ms) ? others : 1
    },
  }
}

export function main(): Int {
  return failures(remaining: cases)
}
