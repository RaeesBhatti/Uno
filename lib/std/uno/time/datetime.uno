import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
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
function floorMod(a: Int, b: Int): Int {
  let remainder = rem(a, b)
  return remainder < 0 ? add(a: remainder, b) : remainder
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
  let within = floorMod(a: seconds, b: 86400)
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
    minute: dt.minute, second: dt.second, millis: floorMod(a: millis, b: 1000),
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

// Reuse literals for the full clock range instead of allocating the digits
// and their padding separately. Wider year and millisecond pairs need no pad.
function twoDigits(value: Int): String {
  return match value {
    0 => "00", 1 => "01", 2 => "02", 3 => "03", 4 => "04", 5 => "05", 6 => "06", 7 => "07", 8 => "08", 9 => "09",
    10 => "10", 11 => "11", 12 => "12", 13 => "13", 14 => "14", 15 => "15", 16 => "16", 17 => "17", 18 => "18", 19 => "19",
    20 => "20", 21 => "21", 22 => "22", 23 => "23", 24 => "24", 25 => "25", 26 => "26", 27 => "27", 28 => "28", 29 => "29",
    30 => "30", 31 => "31", 32 => "32", 33 => "33", 34 => "34", 35 => "35", 36 => "36", 37 => "37", 38 => "38", 39 => "39",
    40 => "40", 41 => "41", 42 => "42", 43 => "43", 44 => "44", 45 => "45", 46 => "46", 47 => "47", 48 => "48", 49 => "49",
    50 => "50", 51 => "51", 52 => "52", 53 => "53", 54 => "54", 55 => "55", 56 => "56", 57 => "57", 58 => "58", 59 => "59",
    _ => int.toString(of: value),
  }
}

function pad(value: Int, width: Int): String {
  if (value >= 0) {
    if (width == 2 && value < 100) { return twoDigits(value) }
    if (width == 4 && value < 10000) {
      return twoDigits(value: div(a: value, b: 100)) + twoDigits(value: rem(a: value, b: 100))
    }
    if (width == 3 && value < 1000) {
      return int.toString(of: div(a: value, b: 100)) + twoDigits(value: rem(a: value, b: 100))
    }
  }
  let text = int.toString(of: value)
  if (value < 0) {
    return "-" + padText(text: string.slice(of: text, from: 1, to: string.length(of: text)), width)
  }
  return padText(text, width)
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
  let weekday = floorMod(a: add(a: daysFromCivil(year: dt.year, month: dt.month, day: dt.day), b: 4), b: 7)
  return weekdayName(index: weekday) + ", " + pad(value: dt.day,  width: 2) + " "
    + monthName(index: dt.month) + " " + pad(value: dt.year,  width: 4)
    + " " + timePart(dt: dt) + " GMT"
}

function digits(source: Bytes, at: Int, keep: Int, acc: Int): Result<Int, DateTimeError> {
  if (at == bytes.length(of: source)) {
    return Ok(acc)
  }
  let octet = match bytes.readU8(of: source, at) | Ok(value) => value | Err(_) => -1
  if (octet < 48 || octet > 57) {
    return Err(DateTimeError(message: "timestamp contains invalid digits"))
  }
  let next = at < keep ? add(a: mul(a: acc, b: 10), b: sub(a: octet, b: 48)) : acc
  return digits(source, at: add(a: at, b: 1), keep, acc: next)
}
function numeric(text: String, start: Int, end: Int): Result<Int, DateTimeError> {
  let part = bytes.fromUtf8(of: string.slice(of: text, from: start, to: end))
  let width = sub(a: end, b: start)
  if (bytes.length(of: part) != width) {
    return Err(DateTimeError(message: "invalid timestamp field width"))
  }
  return digits(source: part, at: 0, keep: width, acc: 0)
}
export function parseRfc3339(text: String): Result<DateTime, DateTimeError> {
  let size = string.length(of: text)
  if (size < 20 || string.slice(of: text, from: 4, to: 5) != "-"
    || string.slice(of: text, from: 7, to: 8) != "-"
    || string.toUpperCase(of: string.slice(of: text, from: 10, to: 11)) != "T"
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
  let last = string.slice(of: text, from: sub(a: size, b: 1), to: size)
  let utc = last == "Z" || last == "z"
  let tzStart = sub(a: size, b: utc ? 1 : 6)
  if (tzStart < 19 || tzStart == 20 || tzStart > 19 && string.slice(of: text, from: 19, to: 20) != ".") {
    return Err(DateTimeError(message: "invalid fractional seconds"))
  }
  let fractional = if (tzStart > 19) {
    let fraction = string.slice(of: text, from: 20, to: tzStart)
    produce try digits(source: bytes.fromUtf8(of: fraction + "00"), at: 0, keep: 3, acc: 0)
  } else { produce 0 }
  let offset = try if (utc) { produce Ok(0) } else {
    let zone = string.slice(of: text, from: tzStart, to: size)
    let sign = string.slice(of: zone, from: 0, to: 1)
    if (string.slice(of: zone, from: 3, to: 4) != ":" || sign != "+" && sign != "-") {
      produce Err(DateTimeError(message: "invalid timezone offset"))
    }
    let hours = try numeric(text: zone, start: 1, end: 3)
    let mins = try numeric(text: zone, start: 4, end: 6)
    if (hours > 23 || mins > 59) {
      produce Err(DateTimeError(message: "timezone offset out of range"))
    }
    let magnitude = add(a: mul(a: hours, b: 60), b: mins)
    produce Ok(sign == "+" ? magnitude : sub(a: 0, b: magnitude))
  }
  let local = DateTime(year: year, month: month, day: day, hour: hour, minute: minute, second: second, millis: fractional)
  let epoch = try toEpochSeconds(dt: local)
  let result = fromEpochSeconds(seconds: sub(a: epoch, b: mul(a: offset, b: 60)))
  if (valid(dt: result) == CalendarInvalid) {
    return Err(DateTimeError(message: "UTC date outside supported calendar range"))
  }
  return Ok(DateTime(year: result.year, month: result.month, day: result.day, hour: result.hour, minute: result.minute, second: result.second, millis: fractional))
}
