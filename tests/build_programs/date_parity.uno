import "uno:time/date" as date
import { Components, type DateError } from "uno:time/date"

function parsedIso(source: String, expected: String): Int {
  return match date.parse(of: source) {
    Err(_) => 0,
    Ok(value) => date.toISOString(date: value) == expected ? 1 : 0,
  }
}

function parity(): Result<Int, DateError> {
  let leap = try date.utc(
    parts: Components(year: 2024, month: 1, day: 29, hour: 3, minute: 4, second: 5, millisecond: 6),
  )
  let shortYear = try date.utc(
    parts: Components(year: 24, month: 0, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0),
  )

  return Ok(
    parsedIso(source: "1970-01-01T01:30:00+01:30", expected: "1970-01-01T00:00:00.000Z") == 1 && parsedIso(source: "0024-01-01T00:00:00.000Z", expected: "0024-01-01T00:00:00.000Z") == 1 && parsedIso(source: "1969-12-31T23:59:59.999Z", expected: "1969-12-31T23:59:59.999Z") == 1 && date.toISOString(date: leap) == "2024-02-29T03:04:05.006Z" && date.getUTCFullYear(date: shortYear) == 1924 && date.toUTCString(date: leap) == "Thu, 29 Feb 2024 03:04:05 GMT" ? 0 : 1,
  )
}

export function main(): Int {
  return match parity() | Ok(code) => code | Err(_) => 2
}
