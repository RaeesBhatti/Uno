// Which fields name a date, and which date they name, is the same on the POSIX and
// web targets in every time zone. Fields far outside their usual range carry.

import "uno:time/date" as date
import { Components, DateOutOfRange, type Date, type DateError } from "uno:time/date"
import "uno:log"

type Reading =
  | Utc
  | Local

type Expectation =
  | Rejected
  | SameAs(parts: Components)
  | Instant(ms: Int)

type Case = Case(name: String, reading: Reading, parts: Components, expected: Expectation)

let epoch: Components = Components(year: 1970, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0)

function read(reading: Reading, parts: Components): Result<Date, DateError> {
  return match reading {
    Utc => date.utc(parts: parts),
    Local => date.fromLocal(parts: parts),
  }
}

let cases: List<Case> = [
  Case(name: "local second above int32", reading: Local, parts: Components(year: 1970, month: 0, day: 1, hour: 0, minute: 0, second: 2147483648, millisecond: 0), expected: Rejected),
  Case(name: "local second below int32", reading: Local, parts: Components(year: 1970, month: 0, day: 1, hour: 0, minute: 0, second: -2147483649, millisecond: 0), expected: Rejected),
  Case(name: "local second at int32", reading: Local, parts: Components(year: 1970, month: 0, day: 1, hour: 0, minute: 0, second: 2147483647, millisecond: 0), expected: SameAs(parts: Components(year: 2038, month: 0, day: 19, hour: 3, minute: 14, second: 7, millisecond: 0))),
  Case(name: "local carry past int32", reading: Local, parts: Components(year: 1970, month: 0, day: 2147483647, hour: 23, minute: 59, second: 59, millisecond: 1000), expected: Rejected),
  Case(name: "local second across a season", reading: Local, parts: Components(year: 2024, month: 0, day: 1, hour: 0, minute: 0, second: 15552000, millisecond: 0), expected: SameAs(parts: Components(year: 2024, month: 5, day: 29, hour: 0, minute: 0, second: 0, millisecond: 0))),
  Case(name: "local minute above int32", reading: Local, parts: Components(year: 1970, month: 0, day: 1, hour: 0, minute: 2147483648, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "local hour below int32", reading: Local, parts: Components(year: 1970, month: 0, day: 1, hour: -2147483649, minute: 0, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "local day above int32", reading: Local, parts: Components(year: 1970, month: 0, day: 2147483648, hour: 0, minute: 0, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "local month above int32", reading: Local, parts: Components(year: 1970, month: 2147483648, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "local year at the integer limit", reading: Local, parts: Components(year: -9007199254740991, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "local range limit", reading: Local, parts: Components(year: 275761, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "local millisecond carry", reading: Local, parts: Components(year: 2024, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 5000000000), expected: SameAs(parts: Components(year: 2024, month: 1, day: 27, hour: 20, minute: 53, second: 20, millisecond: 0))),
  Case(name: "local negative millisecond", reading: Local, parts: Components(year: 2024, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: -1), expected: SameAs(parts: Components(year: 2023, month: 11, day: 31, hour: 23, minute: 59, second: 59, millisecond: 999))),
  Case(name: "local short year", reading: Local, parts: Components(year: 24, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0), expected: SameAs(parts: Components(year: 1924, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0))),
  Case(name: "local far year", reading: Local, parts: Components(year: 1002024, month: -12000000, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0), expected: SameAs(parts: Components(year: 2024, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0))),
  Case(name: "utc second above int32", reading: Utc, parts: Components(year: 1970, month: 0, day: 1, hour: 0, minute: 0, second: 2147483648, millisecond: 0), expected: Instant(ms: 2147483648000)),
  Case(name: "utc month above int32", reading: Utc, parts: Components(year: 1970, month: 2147483648, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "utc far year", reading: Utc, parts: Components(year: 1001970, month: -12000000, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0), expected: Instant(ms: 0)),
  Case(name: "utc hour product", reading: Utc, parts: Components(year: 1970, month: 0, day: 1, hour: 9007199254740991, minute: 0, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "utc sum past the range and back", reading: Utc, parts: Components(year: 1970, month: 0, day: 1, hour: 2500000000, minute: -149999999999, second: 0, millisecond: 0), expected: Instant(ms: 60000)),
  Case(name: "utc product past the web integer range", reading: Utc, parts: Components(year: 1970, month: 0, day: 1, hour: 2510000000, minute: -150600000000, second: 0, millisecond: 0), expected: Rejected),
  Case(name: "utc sum past the web integer range", reading: Utc, parts: Components(year: 1970, month: 0, day: 1, hour: 2500000000, minute: 1000000000, second: -60000000000, millisecond: 0), expected: Rejected),
  Case(name: "utc first instant", reading: Utc, parts: Components(year: -271821, month: 3, day: 20, hour: 0, minute: 0, second: 0, millisecond: 0), expected: Instant(ms: -8640000000000000)),
  Case(name: "utc before the first instant", reading: Utc, parts: Components(year: -271821, month: 3, day: 19, hour: 23, minute: 59, second: 59, millisecond: 999), expected: Rejected),
]

function failures(remaining: List<Case>): Int {
  return match remaining {
    [] => 0,
    [Case(name, reading, parts, expected), ...rest] => {
      let actual = read(reading: reading, parts: parts)
      let held = match expected {
        Rejected => actual == Err(DateOutOfRange),
        SameAs(parts) => actual == read(reading: reading, parts: parts) && actual != read(reading: reading, parts: epoch),
        Instant(ms) => actual == date.fromTime(ms: ms),
      }
      if (!held) {
        log.error(message: "FAIL " + name + ": " + inspect(actual))
      }
      let others = failures(remaining: rest)
      produce held ? others : 1
    },
  }
}

export function main(): Int {
  return failures(remaining: cases)
}
