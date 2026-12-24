// uno:time/date — portable proleptic-Gregorian date arithmetic.
// https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Date
//
// Instant is epoch milliseconds as signed `Int` — same as JS `getTime()` /
// `Date.now()` (negative = before 1970-01-01T00:00:00.000Z).
// Invalid Date is still unrepresentable: `parse` returns Result.

import "uno:int"
import "uno:string"

/// Instant since 1970-01-01T00:00:00.000Z (`Date.prototype.getTime()`).
/// May be negative (pre-epoch), matching JS. Every `Date` lies within the JS range
/// of 100,000,000 days around the epoch, so every accessor below has an answer.
export type Date = Date(private ms: Int)

/// The requested instant is outside the range of `Date`.
export type DateError = | DateOutOfRange

let maximumMs = 8640000000000000

/// Wall-clock fields. Month is 0–11 (January = 0), matching JS `Date`.
export type Components = Components(
  year: Int,
  month: Int,
  day: Int,
  hour: Int,
  minute: Int,
  second: Int,
  millisecond: Int,
)

export type ParseError = ParseError(message: String)

type Parts = Parts(
  year: Int,
  month: Int,
  day: Int,
  weekday: Int,
  hour: Int,
  minute: Int,
  second: Int,
  millisecond: Int,
)

// ── Host boundary ──────────────────────────────────────────────────────

extern "<time.h>" for posix {
  type "int" as CInt(value: Int)
  type "long" as CLong(value: Int)
  type "time_t" as HostTime(value: Int)
  type "struct tm *" as CalendarPointer

  constant "TIME_UTC" as timeUtc: CInt
  constant "NULL" as nullCalendar: CalendarPointer

  storage "struct timespec" as =TimespecStorage {
    zeroed as makeTimespec(): =TimespecStorage
    get "tv_sec" as timespecSeconds(of: *TimespecStorage): HostTime
    get "tv_nsec" as timespecNanoseconds(of: *TimespecStorage): CLong
    end as releaseTimespec(of: =TimespecStorage): void
  }

  storage "time_t" as =TimeStorage {
    zeroed as makeTime(): =TimeStorage
    get value as timeValue(of: *TimeStorage): HostTime
    set value as setTime(of: *TimeStorage, to: HostTime): void
    end as releaseTime(of: =TimeStorage): void
  }

  storage "struct tm" as =CalendarStorage {
    zeroed as makeCalendar(): =CalendarStorage
    get "tm_year" as calendarYear(of: *CalendarStorage): CInt
    get "tm_mon" as calendarMonth(of: *CalendarStorage): CInt
    get "tm_mday" as calendarDay(of: *CalendarStorage): CInt
    get "tm_wday" as calendarWeekday(of: *CalendarStorage): CInt
    get "tm_hour" as calendarHour(of: *CalendarStorage): CInt
    get "tm_min" as calendarMinute(of: *CalendarStorage): CInt
    get "tm_sec" as calendarSecond(of: *CalendarStorage): CInt
    end as releaseCalendar(of: =CalendarStorage): void
  }

  function "timespec_get" as hostGetTime(
    output: *TimespecStorage,
    base: CInt,
  ): CInt
  function "localtime_r" as localTime(
    instant: *TimeStorage,
    output: *CalendarStorage,
  ): CalendarPointer
}

function rawNowMs(unused: Int): Int {
  let =instant = makeTimespec()
  // Every C11 host supports TIME_UTC, the only failure `timespec_get` reports.
  let status = hostGetTime(output: *instant, base: unused == 0 ? timeUtc : timeUtc)
  let seconds = status.value == timeUtc.value ? timespecSeconds(of: *instant).value : 0
  let nanoseconds = timespecNanoseconds(of: *instant).value
  releaseTimespec(of: instant)
  return checkedAdd(
    left: checkedMul(left: seconds, right: 1000),
    right: divide(value: nanoseconds, divisor: 1000000),
  )
}

// `mktime` chooses between the two instants of a repeated hour by what it was last
// asked, so the choice is made here instead: like `Date`, the earlier instant of a
// repeated time, and a skipped time read with the offset in force before the skip.
function rawFromLocal(parts: Components): Result<Int, DateError> {
  let year = if (parts.year >= 0 && parts.year <= 99) {
    produce checkedAdd(left: parts.year, right: 1900)
  } else {
    produce parts.year
  }
  let offsetYear = try exact(value: year - 1900)
  try requireHostInts(values: [offsetYear, parts.month, parts.day, parts.hour, parts.minute, parts.second])
  let second = checkedAdd(left: parts.second, right: floorDiv(value: parts.millisecond, divisor: 1000))
  let minute = checkedAdd(left: parts.minute, right: floorDiv(value: second, divisor: 60))
  let hour = checkedAdd(left: parts.hour, right: floorDiv(value: minute, divisor: 60))
  let day = try hostInt(value: checkedAdd(left: parts.day, right: floorDiv(value: hour, divisor: 24)))
  let days = utcDays(year: year, month: parts.month, day: day, yearRule: LiteralYear)
  let dayMs = try exact(value: days * 86400000)
  let clockMs = utcMsComponents(
    year: 1970,
    month: 0,
    day: 1,
    hour: floorMod(value: hour, divisor: 24),
    minute: floorMod(value: minute, divisor: 60),
    second: floorMod(value: second, divisor: 60),
    millisecond: floorMod(value: parts.millisecond, divisor: 1000),
    yearRule: LiteralYear,
  )
  let wall = try exact(value: dayMs + clockMs)
  // No offset reaches a day, so nothing further out is in the range of `Date`.
  if (wall < checkedNeg(value: probeLimitMs) || wall > probeLimitMs) {
    return Err(DateOutOfRange)
  }
  let before = checkedSub(left: wall, right: localOffset(ms: checkedSub(left: wall, right: 86400000)))
  let after = checkedSub(left: wall, right: localOffset(ms: checkedAdd(left: wall, right: 86400000)))
  let onlyAfter = wallTime(ms: before) != wall && wallTime(ms: after) == wall
  return Ok(onlyAfter ? after : before)
}

function requireHostInts(values: List<Int>): Result<void, DateError> {
  return match values {
    [] => Ok(void),
    [value, ...rest] => match hostInt(value: value) {
      Ok(_) => requireHostInts(values: rest),
      Err(error) => Err(error),
    },
  }
}

let probeLimitMs: Int = 8640000086400000

/// What a local clock shows at the instant `ms`, as milliseconds since it showed
/// the start of 1970.
function wallTime(ms: Int): Int {
  let Parts(year, month, day, weekday: _, hour, minute, second, millisecond) = rawLocalParts(ms: ms)
  return utcMsComponents(year, month, day, hour, minute, second, millisecond, yearRule: LiteralYear)
}

/// Local time minus UTC, in milliseconds, at the instant `ms`.
function localOffset(ms: Int): Int {
  return checkedSub(left: wallTime(ms: ms), right: ms)
}

/// A host whose `time_t` or calendar does not reach `ms` has no local time for it.
/// It is then reported in UTC.
function rawLocalParts(ms: Int): Parts {
  let seconds = floorDiv(value: ms, divisor: 1000)
  let =instant = makeTime()
  setTime(of: *instant, to: HostTime(value: seconds))
  if (timeValue(of: *instant).value != seconds) {
    releaseTime(of: instant)
    return utcPartsFor(ms: ms)
  }
  let =calendar = makeCalendar()
  let result = localTime(instant: *instant, output: *calendar)
  releaseTime(of: instant)
  if (result == nullCalendar) {
    releaseCalendar(of: calendar)
    return utcPartsFor(ms: ms)
  }
  let parts = Parts(
    year: checkedAdd(left: calendarYear(of: *calendar).value, right: 1900),
    month: calendarMonth(of: *calendar).value,
    day: calendarDay(of: *calendar).value,
    weekday: calendarWeekday(of: *calendar).value,
    hour: calendarHour(of: *calendar).value,
    minute: calendarMinute(of: *calendar).value,
    second: calendarSecond(of: *calendar).value,
    millisecond: checkedSub(left: ms, right: checkedMul(left: seconds, right: 1000)),
  )
  releaseCalendar(of: calendar)
  return parts
}

function hostInt(value: Int): Result<Int, DateError> {
  return value < -2147483648 || value > 2147483647 ? Err(DateOutOfRange) : Ok(value)
}

/// A web `Int` ends at 2^53 - 1. A step past it is out of range on every target.
function portable(value: Result<Int, ArithError>): Result<Int, DateError> {
  let found = try exact(value: value)
  return found < -9007199254740991 || found > 9007199254740991 ? Err(DateOutOfRange) : Ok(found)
}

function exact(value: Result<Int, ArithError>): Result<Int, DateError> {
  return match value {
    Ok(found) => Ok(found),
    Err(_) => Err(DateOutOfRange),
  }
}

extern "./date_native_shim.mjs" for web implements {
  nowMs as rawNowMs
  fromLocal as rawFromLocal
  local as rawLocalParts
}

// Web builds use the host's optimized Date implementation for the same
// portable kernels. POSIX builds execute the Uno fallbacks below.
extern "./date_shim.mjs" for web implements {
  parse as parseMilliseconds
  utc as utcMilliseconds
  utcParts as utcPartsFor
  getTimezoneOffset as timezoneOffsetFor
  toISOString as isoStringFor
  toUTCString as utcStringFor
}

// ── Static (Date.*) ────────────────────────────────────────────────────

/// `Date.now()` — epoch milliseconds from the host clock (always ≥ 0 in practice).
export function nowMs(unused: Int): Int {
  return rawNowMs(unused: unused)
}

/// `new Date()` — current instant.
export function now(unused: Int): Date {
  return Date(ms: rawNowMs(unused: unused))
}

/// `new Date(ms)` — instant from epoch milliseconds (may be negative).
export function fromTime(ms: Int): Result<Date, DateError> {
  return ms < checkedNeg(value: maximumMs) || ms > maximumMs ? Err(DateOutOfRange) : Ok(Date(ms: ms))
}

/// `Date.parse` / `new Date(string)`. Rejects only unparsable input (no Invalid Date).
/// Pre-epoch strings yield a `Date` with negative `ms`, same as JS.
export function parse(of: String): Result<Date, ParseError> {
  return match parseMilliseconds(of: of) {
    Err(e) => Err(e),
    Ok(ms) => match fromTime(ms: ms) {
      Ok(date) => Ok(date),
      Err(_) => dateParseFailure(source: of),
    },
  }
}

/// `Date.UTC(...)` — components interpreted as UTC → epoch ms as `Date`.
export function utc(parts: Components): Result<Date, DateError> {
  let ms = try utcMilliseconds(parts: parts)
  return fromTime(ms: ms)
}

/// `new Date(y, m, d, …)` — components in local time zone.
export function fromLocal(parts: Components): Result<Date, DateError> {
  let ms = try rawFromLocal(parts: parts)
  return fromTime(ms: ms)
}

// ── Accessors (Date.prototype.*) ───────────────────────────────────────

/// `date.getTime()` / `date.valueOf()` (may be negative).
export function getTime(date: Date): Int {
  return date.ms
}

export function valueOf(date: Date): Int {
  return date.ms
}

export function getFullYear(date: Date): Int {
  return rawLocalParts(ms: date.ms).year
}

export function getMonth(date: Date): Int {
  return rawLocalParts(ms: date.ms).month
}

export function getDate(date: Date): Int {
  return rawLocalParts(ms: date.ms).day
}

export function getDay(date: Date): Int {
  return rawLocalParts(ms: date.ms).weekday
}

export function getHours(date: Date): Int {
  return rawLocalParts(ms: date.ms).hour
}

export function getMinutes(date: Date): Int {
  return rawLocalParts(ms: date.ms).minute
}

export function getSeconds(date: Date): Int {
  return rawLocalParts(ms: date.ms).second
}

export function getMilliseconds(date: Date): Int {
  return rawLocalParts(ms: date.ms).millisecond
}

export function getUTCFullYear(date: Date): Int {
  return utcPartsFor(ms: date.ms).year
}

export function getUTCMonth(date: Date): Int {
  return utcPartsFor(ms: date.ms).month
}

export function getUTCDate(date: Date): Int {
  return utcPartsFor(ms: date.ms).day
}

export function getUTCDay(date: Date): Int {
  return utcPartsFor(ms: date.ms).weekday
}

export function getUTCHours(date: Date): Int {
  return utcPartsFor(ms: date.ms).hour
}

export function getUTCMinutes(date: Date): Int {
  return utcPartsFor(ms: date.ms).minute
}

export function getUTCSeconds(date: Date): Int {
  return utcPartsFor(ms: date.ms).second
}

export function getUTCMilliseconds(date: Date): Int {
  return utcPartsFor(ms: date.ms).millisecond
}

/// Minutes from local time to UTC (`Date.prototype.getTimezoneOffset`).
export function getTimezoneOffset(date: Date): Int {
  return timezoneOffsetFor(ms: date.ms)
}

// ── Formatting ─────────────────────────────────────────────────────────

export function toISOString(date: Date): String {
  return isoStringFor(ms: date.ms)
}

export function toUTCString(date: Date): String {
  return utcStringFor(ms: date.ms)
}

export function toString(date: Date): String {
  let parts = rawLocalParts(ms: date.ms)
  return localDateText(parts: parts) + " " + localTimeText(
    parts: parts,
    offsetMinutes: timezoneOffsetFor(ms: date.ms),
  )
}

export function toDateString(date: Date): String {
  return localDateText(parts: rawLocalParts(ms: date.ms))
}

export function toTimeString(date: Date): String {
  return localTimeText(
    parts: rawLocalParts(ms: date.ms),
    offsetMinutes: timezoneOffsetFor(ms: date.ms),
  )
}

/// `date.toJSON()` — same as `toISOString` for representable instants.
export function toJSON(date: Date): String {
  return isoStringFor(ms: date.ms)
}

// ── Comparison (by epoch ms) ───────────────────────────────────────────

export function eq(left: Date, right: Date): Bool {
  return left.ms == right.ms
}

export function lt(left: Date, right: Date): Bool {
  return left.ms < right.ms
}

export function le(left: Date, right: Date): Bool {
  return left.ms <= right.ms
}

export function gt(left: Date, right: Date): Bool {
  return left.ms > right.ms
}

export function ge(left: Date, right: Date): Bool {
  return left.ms >= right.ms
}

// ── Portable calendar kernel ───────────────────────────────────────────

type Civil = Civil(year: Int, month: Int, day: Int)
type Fraction = Fraction(value: Int, next: Int, digits: Int)

function parseMilliseconds(of: String): Result<Int, ParseError> {
  let length = string.length(of: of)
  if (length < 10 || string.slice(of: of, from: 4, to: 5) != "-"
    || string.slice(of: of, from: 7, to: 8) != "-") {
    return dateParseFailure(source: of)
  }
  let year = try dateDigits(source: of, from: 0, to: 4)
  let month = try dateDigits(source: of, from: 5, to: 7)
  let day = try dateDigits(source: of, from: 8, to: 10)
  if (month < 1 || month > 12 || day < 1 || day > monthDays(year: year, month: month)) {
    return dateParseFailure(source: of)
  }
  if (length == 10) {
    return Ok(utcMsComponents(
      year: year, month: checkedSub(left: month, right: 1), day: day,
      hour: 0, minute: 0, second: 0, millisecond: 0,
      yearRule: LiteralYear,
    ))
  }
  let separator = string.slice(of: of, from: 10, to: 11)
  if ((separator != "T" && separator != " ") || length < 16
    || string.slice(of: of, from: 13, to: 14) != ":") {
    return dateParseFailure(source: of)
  }
  let hour = try dateDigits(source: of, from: 11, to: 13)
  let minute = try dateDigits(source: of, from: 14, to: 16)
  if (hour > 23 || minute > 59) { return dateParseFailure(source: of) }
  let seconds = if (length >= 19 && string.slice(of: of, from: 16, to: 17) == ":") {
    produce try dateDigits(source: of, from: 17, to: 19)
  } else {
    produce 0
  }
  if (seconds > 59) { return dateParseFailure(source: of) }
  let afterSeconds = if (length >= 19 && string.slice(of: of, from: 16, to: 17) == ":") {
    produce 19
  } else {
    produce 16
  }
  let fraction = if (afterSeconds < length
    && string.slice(of: of, from: afterSeconds, to: checkedAdd(left: afterSeconds, right: 1)) == ".") {
    produce try readFraction(
      source: of,
      at: checkedAdd(left: afterSeconds, right: 1),
      value: 0,
      digits: 0,
    )
  } else {
    produce Fraction(value: 0, next: afterSeconds, digits: 0)
  }
  if (afterSeconds < length
    && string.slice(of: of, from: afterSeconds, to: checkedAdd(left: afterSeconds, right: 1)) == "."
    && fraction.digits == 0) {
    return dateParseFailure(source: of)
  }
  let millisecond = match fraction.digits {
    0 | 3 => fraction.value,
    1 => checkedMul(left: fraction.value, right: 100),
    2 => checkedMul(left: fraction.value, right: 10),
    _ => fraction.value,
  }
  let base = Components(
    year: year,
    month: checkedSub(left: month, right: 1),
    day: day,
    hour: hour,
    minute: minute,
    second: seconds,
    millisecond: millisecond,
  )
  if (fraction.next == length) {
    return match rawFromLocal(parts: base) {
      Ok(ms) => Ok(ms),
      Err(_) => dateParseFailure(source: of),
    }
  }
  let zone = string.slice(
    of: of,
    from: fraction.next,
    to: checkedAdd(left: fraction.next, right: 1),
  )
  let utcValue = utcMsComponents(
    year: year, month: checkedSub(left: month, right: 1), day: day,
    hour: hour, minute: minute, second: seconds, millisecond: millisecond,
    yearRule: LiteralYear,
  )
  if (zone == "Z" && checkedAdd(left: fraction.next, right: 1) == length) {
    return Ok(utcValue)
  }
  if ((zone == "+" || zone == "-")
    && checkedAdd(left: fraction.next, right: 6) == length
    && string.slice(
      of: of,
      from: checkedAdd(left: fraction.next, right: 3),
      to: checkedAdd(left: fraction.next, right: 4),
    ) == ":") {
    let offsetHour = try dateDigits(
      source: of,
      from: checkedAdd(left: fraction.next, right: 1),
      to: checkedAdd(left: fraction.next, right: 3),
    )
    let offsetMinute = try dateDigits(
      source: of,
      from: checkedAdd(left: fraction.next, right: 4),
      to: checkedAdd(left: fraction.next, right: 6),
    )
    if (offsetHour > 23 || offsetMinute > 59) { return dateParseFailure(source: of) }
    let offset = checkedAdd(
      left: checkedMul(left: offsetHour, right: 60),
      right: offsetMinute,
    )
    let signed = if (zone == "-") { produce checkedNeg(value: offset) } else { produce offset }
    return Ok(checkedSub(left: utcValue, right: checkedMul(left: signed, right: 60000)))
  }
  return dateParseFailure(source: of)
}

function readFraction(source: String, at: Int, value: Int, digits: Int): Result<Fraction, ParseError> {
  if (at >= string.length(of: source)) {
    return Ok(Fraction(value: value, next: at, digits: digits))
  }
  let next = checkedAdd(left: at, right: 1)
  return match int.fromString(of: string.slice(of: source, from: at, to: next)) {
    Err(_) => Ok(Fraction(value: value, next: at, digits: digits)),
    Ok(digit) => readFraction(
      source: source,
      at: next,
      value: if (digits < 3) {
        produce checkedAdd(left: checkedMul(left: value, right: 10), right: digit)
      } else {
        produce value
      },
      digits: checkedAdd(left: digits, right: 1),
    ),
  }
}

function dateDigits(source: String, from: Int, to: Int): Result<Int, ParseError> {
  return match int.fromString(of: string.slice(of: source, from: from, to: to)) {
    Err(_) => dateParseFailure(source: source),
    Ok(value) => Ok(value),
  }
}

function dateParseFailure<T>(source: String): Result<T, ParseError> {
  return Err(ParseError(message: "unparsable date: " + source))
}

function utcMilliseconds(parts: Components): Result<Int, DateError> {
  let year = try hostInt(value: parts.year)
  let month = try hostInt(value: parts.month)
  let day = try hostInt(value: parts.day)
  let days = utcDays(year: year, month: month, day: day, yearRule: OffsetShortYear)
  let dayMs = try portable(value: days * 86400000)
  let hourMs = try portable(value: parts.hour * 3600000)
  let minuteMs = try portable(value: parts.minute * 60000)
  let secondMs = try portable(value: parts.second * 1000)
  let hours = try portable(value: dayMs + hourMs)
  let minutes = try portable(value: hours + minuteMs)
  let seconds = try portable(value: minutes + secondMs)
  return portable(value: seconds + parts.millisecond)
}

/// Whether years 0..99 count from 1900, as `Date.UTC` counts them.
type YearRule =
  | OffsetShortYear
  | LiteralYear

/// Every argument comes from a parsed or an existing date, so no sum overflows.
function utcMsComponents(
  year: Int,
  month: Int,
  day: Int,
  hour: Int,
  minute: Int,
  second: Int,
  millisecond: Int,
  yearRule: YearRule,
): Int {
  return checkedAdd(
    left: checkedAdd(
      left: checkedAdd(
        left: checkedAdd(
          left: checkedMul(left: utcDays(year: year, month: month, day: day, yearRule: yearRule), right: 86400000),
          right: checkedMul(left: hour, right: 3600000),
        ),
        right: checkedMul(left: minute, right: 60000),
      ),
      right: checkedMul(left: second, right: 1000),
    ),
    right: millisecond,
  )
}

function utcDays(year: Int, month: Int, day: Int, yearRule: YearRule): Int {
  let baseYear = if (yearRule == OffsetShortYear && year >= 0 && year <= 99) {
    produce checkedAdd(left: year, right: 1900)
  } else {
    produce year
  }
  let yearOffset = floorDiv(value: month, divisor: 12)
  let normalizedYear = checkedAdd(left: baseYear, right: yearOffset)
  let normalizedMonth = checkedSub(
    left: month,
    right: checkedMul(left: yearOffset, right: 12),
  )
  return checkedAdd(
    left: daysFromCivil(
      year: normalizedYear,
      month: checkedAdd(left: normalizedMonth, right: 1),
      day: 1,
    ),
    right: checkedSub(left: day, right: 1),
  )
}

function daysFromCivil(year: Int, month: Int, day: Int): Int {
  let adjustedYear = if (month <= 2) { produce checkedSub(left: year, right: 1) } else { produce year }
  let era = divide(
    value: if (adjustedYear >= 0) {
      produce adjustedYear
    } else {
      produce checkedSub(left: adjustedYear, right: 399)
    },
    divisor: 400,
  )
  let yearOfEra = checkedSub(left: adjustedYear, right: checkedMul(left: era, right: 400))
  let shiftedMonth = checkedAdd(left: month, right: if (month > 2) { produce -3 } else { produce 9 })
  let dayOfYear = checkedAdd(
    left: divide(value: checkedAdd(left: checkedMul(left: 153, right: shiftedMonth), right: 2), divisor: 5),
    right: checkedSub(left: day, right: 1),
  )
  let dayOfEra = checkedAdd(
    left: checkedAdd(
      left: checkedSub(
        left: checkedAdd(
          left: checkedMul(left: yearOfEra, right: 365),
          right: divide(value: yearOfEra, divisor: 4),
        ),
        right: divide(value: yearOfEra, divisor: 100),
      ),
      right: dayOfYear,
    ),
    right: 0,
  )
  return checkedSub(
    left: checkedAdd(left: checkedMul(left: era, right: 146097), right: dayOfEra),
    right: 719468,
  )
}

function civilFromDays(days: Int): Civil {
  let shifted = checkedAdd(left: days, right: 719468)
  let era = divide(
    value: if (shifted >= 0) { produce shifted } else { produce checkedSub(left: shifted, right: 146096) },
    divisor: 146097,
  )
  let dayOfEra = checkedSub(left: shifted, right: checkedMul(left: era, right: 146097))
  let yearOfEra = divide(
    value: checkedSub(
      left: checkedAdd(
        left: checkedSub(left: dayOfEra, right: divide(value: dayOfEra, divisor: 1460)),
        right: divide(value: dayOfEra, divisor: 36524),
      ),
      right: divide(value: dayOfEra, divisor: 146096),
    ),
    divisor: 365,
  )
  let year = checkedAdd(left: yearOfEra, right: checkedMul(left: era, right: 400))
  let dayOfYear = checkedSub(
    left: dayOfEra,
    right: checkedSub(
      left: checkedAdd(
        left: checkedMul(left: 365, right: yearOfEra),
        right: divide(value: yearOfEra, divisor: 4),
      ),
      right: divide(value: yearOfEra, divisor: 100),
    ),
  )
  let monthPrime = divide(
    value: checkedAdd(left: checkedMul(left: 5, right: dayOfYear), right: 2),
    divisor: 153,
  )
  let day = checkedAdd(
    left: checkedSub(
      left: dayOfYear,
      right: divide(
        value: checkedAdd(left: checkedMul(left: 153, right: monthPrime), right: 2),
        divisor: 5,
      ),
    ),
    right: 1,
  )
  let month = checkedAdd(left: monthPrime, right: if (monthPrime < 10) { produce 3 } else { produce -9 })
  return Civil(
    year: checkedAdd(left: year, right: if (month <= 2) { produce 1 } else { produce 0 }),
    month: month,
    day: day,
  )
}

function utcPartsFor(ms: Int): Parts {
  let days = floorDiv(value: ms, divisor: 86400000)
  let withinDay = checkedSub(left: ms, right: checkedMul(left: days, right: 86400000))
  let civil = civilFromDays(days: days)
  let hour = divide(value: withinDay, divisor: 3600000)
  let afterHour = remainder(value: withinDay, divisor: 3600000)
  let minute = divide(value: afterHour, divisor: 60000)
  let afterMinute = remainder(value: afterHour, divisor: 60000)
  let second = divide(value: afterMinute, divisor: 1000)
  let weekdayRaw = remainder(value: checkedAdd(left: days, right: 4), divisor: 7)
  return Parts(
    year: civil.year,
    month: checkedSub(left: civil.month, right: 1),
    day: civil.day,
    weekday: if (weekdayRaw < 0) { produce checkedAdd(left: weekdayRaw, right: 7) } else { produce weekdayRaw },
    hour: hour,
    minute: minute,
    second: second,
    millisecond: remainder(value: afterMinute, divisor: 1000),
  )
}

function timezoneOffsetFor(ms: Int): Int {
  let local = rawLocalParts(ms: ms)
  let localAsUtc = utcMsComponents(
    year: local.year, month: local.month, day: local.day,
    hour: local.hour, minute: local.minute, second: local.second,
    millisecond: local.millisecond, yearRule: LiteralYear,
  )
  return divide(value: checkedSub(left: ms, right: localAsUtc), divisor: 60000)
}

function isoStringFor(ms: Int): String {
  let parts = utcPartsFor(ms: ms)
  let year = if (parts.year >= 0 && parts.year <= 9999) {
    produce pad(value: parts.year, width: 4)
  } else if (parts.year < 0) {
    produce "-" + pad(value: checkedNeg(value: parts.year), width: 6)
  } else {
    produce "+" + pad(value: parts.year, width: 6)
  }
  return year + "-" + pad(value: checkedAdd(left: parts.month, right: 1), width: 2)
    + "-" + pad(value: parts.day, width: 2) + "T" + pad(value: parts.hour, width: 2)
    + ":" + pad(value: parts.minute, width: 2) + ":" + pad(value: parts.second, width: 2)
    + "." + pad(value: parts.millisecond, width: 3) + "Z"
}

function utcStringFor(ms: Int): String {
  let parts = utcPartsFor(ms: ms)
  return weekdayName(value: parts.weekday) + ", " + pad(value: parts.day, width: 2)
    + " " + monthName(value: parts.month) + " " + pad(value: parts.year, width: 4)
    + " " + pad(value: parts.hour, width: 2) + ":" + pad(value: parts.minute, width: 2)
    + ":" + pad(value: parts.second, width: 2) + " GMT"
}

function localDateText(parts: Parts): String {
  return weekdayName(value: parts.weekday) + " " + monthName(value: parts.month)
    + " " + pad(value: parts.day, width: 2) + " " + pad(value: parts.year, width: 4)
}

function localTimeText(parts: Parts, offsetMinutes: Int): String {
  // getTimezoneOffset is local -> UTC, while the displayed GMT suffix is
  // UTC -> local. Keep that sign conversion visible in Uno.
  let displayOffset = checkedSub(left: 0, right: offsetMinutes)
  let absolute = if (displayOffset < 0) {
    produce checkedSub(left: 0, right: displayOffset)
  } else {
    produce displayOffset
  }
  let hours = divide(value: absolute, divisor: 60)
  let minutes = remainder(value: absolute, divisor: 60)
  return pad(value: parts.hour, width: 2) + ":" + pad(value: parts.minute, width: 2)
    + ":" + pad(value: parts.second, width: 2) + " GMT"
    + if (displayOffset < 0) { produce "-" } else { produce "+" }
    + pad(value: hours, width: 2) + pad(value: minutes, width: 2)
}

function pad(value: Int, width: Int): String {
  let text = int.toString(of: value)
  return if (string.length(of: text) >= width) { produce text } else {
    produce padText(text: text, missing: checkedSub(left: width, right: string.length(of: text)))
  }
}

function padText(text: String, missing: Int): String {
  return if (missing <= 0) { produce text } else {
    produce padText(text: "0" + text, missing: checkedSub(left: missing, right: 1))
  }
}

function weekdayName(value: Int): String {
  return match value | 0 => "Sun" | 1 => "Mon" | 2 => "Tue" | 3 => "Wed"
    | 4 => "Thu" | 5 => "Fri" | _ => "Sat"
}

function monthName(value: Int): String {
  return match value | 0 => "Jan" | 1 => "Feb" | 2 => "Mar" | 3 => "Apr"
    | 4 => "May" | 5 => "Jun" | 6 => "Jul" | 7 => "Aug" | 8 => "Sep"
    | 9 => "Oct" | 10 => "Nov" | _ => "Dec"
}

function monthDays(year: Int, month: Int): Int {
  return match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
    4 | 6 | 9 | 11 => 30,
    _ => if (remainder(value: year, divisor: 4) == 0
      && (remainder(value: year, divisor: 100) != 0
        || remainder(value: year, divisor: 400) == 0)) {
      produce 29
    } else {
      produce 28
    },
  }
}

function floorDiv(value: Int, divisor: Int): Int {
  let quotient = divide(value: value, divisor: divisor)
  return if (remainder(value: value, divisor: divisor) < 0) {
    produce checkedSub(left: quotient, right: 1)
  } else {
    produce quotient
  }
}

function floorMod(value: Int, divisor: Int): Int {
  return checkedSub(left: value, right: checkedMul(left: floorDiv(value: value, divisor: divisor), right: divisor))
}

function checkedAdd(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => left
}

function checkedSub(left: Int, right: Int): Int {
  return match left - right | Ok(value) => value | Err(_) => left
}

function checkedMul(left: Int, right: Int): Int {
  return match left * right | Ok(value) => value | Err(_) => left
}

function checkedNeg(value: Int): Int {
  return checkedSub(left: 0, right: value)
}

function divide(value: Int, divisor: Int): Int {
  return match value / divisor | Ok(result) => result | Err(_) => value
}

function remainder(value: Int, divisor: Int): Int {
  return match value % divisor | Ok(result) => result | Err(_) => value
}
