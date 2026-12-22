import "uno:int" as int
import "uno:string" as string

export type DateTime = DateTime(
  year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, millis: Int,
)
export type DateTimeError = DateTimeError(message: String)
type Civil = Civil(year: Int, month: Int, day: Int)

function add(a: Int, b: Int): Int {
  return match a + b | Ok(v) => v | Err(_) => panic("datetime arithmetic overflow")
}
function sub(a: Int, b: Int): Int {
  return match a - b | Ok(v) => v | Err(_) => panic("datetime arithmetic overflow")
}
function mul(a: Int, b: Int): Int {
  return match a * b | Ok(v) => v | Err(_) => panic("datetime arithmetic overflow")
}
function div(a: Int, b: Int): Int {
  return match a / b | Ok(v) => v | Err(_) => panic("datetime division invariant")
}
function rem(a: Int, b: Int): Int {
  return match a % b | Ok(v) => v | Err(_) => panic("datetime division invariant")
}
function floorDiv(a: Int, b: Int): Int {
  let quotient = div(a: a, b: b)
  return if (rem(a: a, b: b) < 0) { produce sub(a: quotient, b: 1) } else { produce quotient }
}

// Howard Hinnant's proleptic Gregorian civil calendar; Unix epoch offset 719468.
function daysFromCivil(year: Int, month: Int, day: Int): Int {
  let y = if (month <= 2) { produce sub(a: year, b: 1) } else { produce year }
  let era = floorDiv(a: y, b: 400)
  let yoe = sub(a: y, b: mul(a: era, b: 400))
  let m = add(a: month, b: if (month > 2) { produce -3 } else { produce 9 })
  let doy = add(a: div(a: add(a: mul(a: 153, b: m), b: 2), b: 5), b: sub(a: day, b: 1))
  let doe = add(a: sub(a: add(a: mul(a: yoe, b: 365), b: div(a: yoe, b: 4)), b: div(a: yoe, b: 100)), b: doy)
  return sub(a: add(a: mul(a: era, b: 146097), b: doe), b: 719468)
}

function civilFromDays(days: Int): Civil {
  let z = add(a: days, b: 719468)
  let era = floorDiv(a: z, b: 146097)
  let doe = sub(a: z, b: mul(a: era, b: 146097))
  let yoe = div(a: sub(a: add(a: sub(a: doe, b: div(a: doe, b: 1460)), b: div(a: doe, b: 36524)), b: div(a: doe, b: 146096)), b: 365)
  let y = add(a: yoe, b: mul(a: era, b: 400))
  let doy = sub(a: doe, b: sub(a: add(a: mul(a: 365, b: yoe), b: div(a: yoe, b: 4)), b: div(a: yoe, b: 100)))
  let mp = div(a: add(a: mul(a: 5, b: doy), b: 2), b: 153)
  let d = add(a: sub(a: doy, b: div(a: add(a: mul(a: 153, b: mp), b: 2), b: 5)), b: 1)
  let m = add(a: mp, b: if (mp < 10) { produce 3 } else { produce -9 })
  return Civil(year: add(a: y, b: if (m <= 2) { produce 1 } else { produce 0 }), month: m, day: d)
}

export function fromEpochSeconds(seconds: Int): DateTime {
  let day = floorDiv(a: seconds, b: 86400)
  let within = sub(a: seconds, b: mul(a: day, b: 86400))
  let civil = civilFromDays(days: day)
  return DateTime(
    year: civil.year, month: civil.month, day: civil.day,
    hour: div(a: within, b: 3600), minute: rem(a: div(a: within, b: 60), b: 60),
    second: rem(a: within, b: 60), millis: 0,
  )
}

export function fromEpochMillis(millis: Int): DateTime {
  let secs = floorDiv(a: millis, b: 1000)
  let dt = fromEpochSeconds(seconds: secs)
  return DateTime(
    year: dt.year, month: dt.month, day: dt.day, hour: dt.hour,
    minute: dt.minute, second: dt.second, millis: sub(a: millis, b: mul(a: secs, b: 1000)),
  )
}

function daysInMonth(year: Int, month: Int): Int {
  return match month {
    2 => if (rem(a: year, b: 4) == 0 && (rem(a: year, b: 100) != 0 || rem(a: year, b: 400) == 0)) { produce 29 } else { produce 28 },
    4 | 6 | 9 | 11 => 30,
    _ => 31,
  }
}

type CalendarStatus = CalendarValid | CalendarInvalid
function valid(dt: DateTime): CalendarStatus {
  return if (dt.year >= 1 && dt.year <= 9999
    && dt.month >= 1 && dt.month <= 12
    && dt.day >= 1 && dt.day <= daysInMonth(year: dt.year,  month: dt.month)
    && dt.hour >= 0 && dt.hour < 24 && dt.minute >= 0 && dt.minute < 60
    && dt.second >= 0 && dt.second < 60 && dt.millis >= 0 && dt.millis < 1000) {
    produce CalendarValid
  } else {
    produce CalendarInvalid
  }
}

export function toEpochSeconds(dt: DateTime): Result<Int, DateTimeError> {
  if (valid(dt: dt) == CalendarInvalid) {
    return Err(DateTimeError(message: "invalid UTC calendar date or time"))
  }
  let days = daysFromCivil(year: dt.year, month: dt.month, day: dt.day)
  return Ok(add(a: add(a: add(a: mul(a: days, b: 86400), b: mul(a: dt.hour, b: 3600)), b: mul(a: dt.minute, b: 60)), b: dt.second))
}

export function toEpochMillis(dt: DateTime): Result<Int, DateTimeError> {
  let seconds = try toEpochSeconds(dt: dt)
  return Ok(add(a: mul(a: seconds, b: 1000), b: dt.millis))
}

function pad(value: Int, width: Int): String {
  let text = int.toString(of: value)
  return if (string.length(of: text) < width) { produce padText(text: text,  width: width) } else { produce text }
}
function padText(text: String, width: Int): String {
  return if (string.length(of: text) < width) { produce padText(text: "0" + text,  width: width) } else { produce text }
}
function datePart(dt: DateTime): String {
  return pad(value: dt.year,  width: 4) + "-" + pad(value: dt.month,  width: 2) + "-" + pad(value: dt.day,  width: 2)
}
function timePart(dt: DateTime): String {
  return pad(value: dt.hour,  width: 2) + ":" + pad(value: dt.minute,  width: 2) + ":" + pad(value: dt.second,  width: 2)
}

export function formatRfc3339(dt: DateTime): String {
  let fraction = if (dt.millis == 0) { produce "" } else { produce "." + pad(value: dt.millis,  width: 3) }
  return datePart(dt: dt) + "T" + timePart(dt: dt) + fraction + "Z"
}
export function formatRfc3339Millis(dt: DateTime): String {
  return datePart(dt: dt) + "T" + timePart(dt: dt) + "." + pad(value: dt.millis,  width: 3) + "Z"
}
export function formatAwsAmzDate(dt: DateTime): String {
  return formatAwsDateStamp(dt: dt) + "T" + pad(value: dt.hour,  width: 2)
    + pad(value: dt.minute,  width: 2) + pad(value: dt.second,  width: 2) + "Z"
}
export function formatAwsDateStamp(dt: DateTime): String {
  return pad(value: dt.year,  width: 4) + pad(value: dt.month,  width: 2) + pad(value: dt.day,  width: 2)
}

function weekdayName(index: Int): String {
  return match index { 0 => "Sun", 1 => "Mon", 2 => "Tue", 3 => "Wed", 4 => "Thu", 5 => "Fri", _ => "Sat" }
}
function monthName(index: Int): String {
  return match index {
    1 => "Jan", 2 => "Feb", 3 => "Mar", 4 => "Apr", 5 => "May", 6 => "Jun",
    7 => "Jul", 8 => "Aug", 9 => "Sep", 10 => "Oct", 11 => "Nov", _ => "Dec",
  }
}
export function formatHttpDate(dt: DateTime): String {
  let weekday = rem(a: add(a: daysFromCivil(year: dt.year, month: dt.month, day: dt.day), b: 4), b: 7)
  let normalized = if (weekday < 0) { produce add(a: weekday, b: 7) } else { produce weekday }
  return weekdayName(index: normalized) + ", " + pad(value: dt.day,  width: 2) + " "
    + monthName(index: dt.month) + " " + pad(value: dt.year,  width: 4)
    + " " + timePart(dt: dt) + " GMT"
}

function numeric(text: String, start: Int, end: Int): Result<Int, DateTimeError> {
  let part = string.slice(of: text, from: start, to: end)
  if (string.length(of: part) != sub(a: end, b: start)) {
    return Err(DateTimeError(message: "truncated timestamp"))
  }
  return match int.fromString(of: part) {
    Ok(value) => {
      let digits = string.length(of: part)
      if (digits == 2 && pad(value: value,  width: 2) != part
        || digits == 4 && pad(value: value,  width: 4) != part) {
        produce Err(DateTimeError(message: "timestamp contains invalid digits"))
      } else {
        produce Ok(value)
      }
    },
    Err(_) => Err(DateTimeError(message: "timestamp contains invalid digits")),
  }
}
export function parseRfc3339(text: String): Result<DateTime, DateTimeError> {
  let size = string.length(of: text)
  if (size < 20 || string.slice(of: text, from: 4, to: 5) != "-"
    || string.slice(of: text, from: 7, to: 8) != "-"
    || string.slice(of: text, from: 10, to: 11) != "T"
    || string.slice(of: text, from: 13, to: 14) != ":"
    || string.slice(of: text, from: 16, to: 17) != ":") {
    return Err(DateTimeError(message: "invalid RFC 3339 timestamp"))
  }
  let year = try numeric(text: text, start: 0, end: 4)
  let month = try numeric(text: text, start: 5, end: 7)
  let day = try numeric(text: text, start: 8, end: 10)
  let hour = try numeric(text: text, start: 11, end: 13)
  let minute = try numeric(text: text, start: 14, end: 16)
  let second = try numeric(text: text, start: 17, end: 19)
  let tail = string.slice(of: text, from: 19, to: size)
  let dot = string.slice(of: tail, from: 0, to: 1) == "."
  let tzStart = if (dot) {
    produce match string.indexOf(of: tail, needle: "Z", from: 1) {
      Some(at) => at,
      None => match string.indexOf(of: tail, needle: "+", from: 1) {
        Some(at) => at,
        None => match string.indexOf(of: tail, needle: "-", from: 1) {
          Some(at) => at,
          None => size,
        },
      },
    }
  } else { produce 0 }
  let fraction = if (dot) { produce string.slice(of: tail, from: 1, to: tzStart) } else { produce "" }
  if (dot && (string.length(of: fraction) == 0 || string.length(of: fraction) > 9)) {
    return Err(DateTimeError(message: "invalid fractional seconds"))
  }
  let fractional = if (dot) {
    produce try fractionMillis(text: fraction,  at: 0,  acc: 0)
  } else { produce 0 }
  let zone = string.slice(of: tail, from: tzStart, to: string.length(of: tail))
  if (zone != "Z" && (string.length(of: zone) != 6 || string.slice(of: zone, from: 3, to: 4) != ":"
    || (string.slice(of: zone, from: 0, to: 1) != "+" && string.slice(of: zone, from: 0, to: 1) != "-"))) {
    return Err(DateTimeError(message: "invalid timezone offset"))
  }
  if (zone != "Z") {
    let zoneHour = try numeric(text: zone, start: 1, end: 3)
    let zoneMinute = try numeric(text: zone, start: 4, end: 6)
    if (zoneHour > 23 || zoneMinute > 59) {
      return Err(DateTimeError(message: "timezone offset out of range"))
    }
  }
  let offset = if (zone == "Z") { produce 0 } else {
    let hours = try numeric(text: zone, start: 1, end: 3)
    let mins = try numeric(text: zone, start: 4, end: 6)
    let magnitude = add(a: mul(a: hours, b: 60), b: mins)
    produce if (string.slice(of: zone, from: 0, to: 1) == "+") { produce magnitude } else { produce sub(a: 0, b: magnitude) }
  }
  let local = DateTime(year: year, month: month, day: day, hour: hour, minute: minute, second: second, millis: fractional)
  let epoch = try toEpochSeconds(dt: local)
  let result = fromEpochSeconds(seconds: sub(a: epoch, b: mul(a: offset, b: 60)))
  return Ok(DateTime(year: result.year, month: result.month, day: result.day, hour: result.hour, minute: result.minute, second: result.second, millis: fractional))
}
function fractionMillis(text: String, at: Int, acc: Int): Result<Int, DateTimeError> {
  if (at == string.length(of: text)) {
    return Ok(if (at == 1) { produce mul(a: acc, b: 100) } else if (at == 2) { produce mul(a: acc, b: 10) } else { produce acc })
  }
  let ch = string.slice(of: text, from: at, to: add(a: at, b: 1))
  let digit = try numeric(text: ch, start: 0, end: 1)
  let next = if (at < 3) { produce add(a: mul(a: acc, b: 10), b: digit) } else { produce acc }
  return fractionMillis(text: text,  at: add(a: at, b: 1),  acc: next)
}
