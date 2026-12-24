import "uno:time/date" as date
import { Components, type DateError } from "uno:time/date"

// Run with TZ=UTC so the host boundary has one deterministic civil-time
// contract on every POSIX machine.
function parity(): Result<Int, DateError> {
  let normalized = try date.fromLocal(parts: Components(
    year: 2024,
    month: 12,
    day: 1,
    hour: 0,
    minute: 0,
    second: 0,
    millisecond: 6,
  ))
  let beforeEpoch = try date.fromTime(ms: -1)
  return Ok(if (date.toISOString(date: normalized) == "2025-01-01T00:00:00.006Z"
    && date.getFullYear(date: normalized) == 2025
    && date.getMonth(date: normalized) == 0
    && date.getDate(date: normalized) == 1
    && date.getMilliseconds(date: normalized) == 6
    && date.toString(date: beforeEpoch) == "Wed Dec 31 1969 23:59:59 GMT+0000"
    && date.toDateString(date: beforeEpoch) == "Wed Dec 31 1969"
    && date.toTimeString(date: beforeEpoch) == "23:59:59 GMT+0000") {
    produce 0
  } else {
    produce 1
  })
}

export function main(): Int {
  return match parity() {
    Ok(code) => code,
    Err(_) => 2,
  }
}
