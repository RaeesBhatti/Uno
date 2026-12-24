// Host Date kernels for uno:time/date (portable across JS hosts).
// Epoch ms are signed integers — negative is pre-1970, matching JS Date.
import { Ok, Err, freeze, nullaryCtor } from "../../uno_runtime.mjs";

const DateOutOfRange = nullaryCtor("DateOutOfRange");

const MS_PER_DAY = 86400000;

/** Whether the POSIX build's C `int` calendar fields hold every value. */
function hostInts(...values) {
  return values.every((value) => value >= -2147483648 && value <= 2147483647);
}

/** The remainder of floored division, from 0 to `size - 1`. */
function within(value, size) {
  return value - Math.floor(value / size) * size;
}

/**
 * The same month in a year from 1970 to 2369 and the days between the two. The
 * calendar repeats every 400 years, and a host `Date` rejects a far year even
 * when the day brings the instant back into range.
 */
function nearYear(year, month) {
  const base = (year >= 0 && year <= 99 ? year + 1900 : year) + Math.floor(month / 12);
  const cycles = Math.floor((base - 1970) / 400);
  return { year: base - cycles * 400, month: within(month, 12), days: cycles * 146097 };
}

/**
 * @param {unknown} _unused
 * @returns {number}
 */
export function nowMs(_unused) {
  return Date.now();
}

/**
 * @param {string} of
 * @returns {import("../../uno_runtime.mjs").Ok | import("../../uno_runtime.mjs").Err}
 */
export function parse(of) {
  const ms = Date.parse(String(of));
  if (Number.isNaN(ms)) {
    // Single-ctor shape ParseError → tag-free record.
    return Err(freeze({ message: "unparsable date: " + String(of) }));
  }
  return Ok(ms);
}

/**
 * @param {{ year: number, month: number, day: number, hour: number, minute: number, second: number, millisecond: number }} parts
 * @returns {number}
 */
export function utc(parts) {
  if (!hostInts(parts.year, parts.month, parts.day)) return Err(DateOutOfRange);
  const near = nearYear(parts.year, parts.month);
  const days = Date.UTC(near.year, near.month, 1) / MS_PER_DAY + near.days + parts.day - 1;
  // Uno's checked arithmetic, in the order the POSIX build adds the fields.
  let total = 0;
  for (const term of [days * MS_PER_DAY, parts.hour * 3600000, parts.minute * 60000, parts.second * 1000, parts.millisecond]) {
    total += term;
    if (!Number.isSafeInteger(term) || !Number.isSafeInteger(total)) return Err(DateOutOfRange);
  }
  return Ok(total);
}

/**
 * @param {{ year: number, month: number, day: number, hour: number, minute: number, second: number, millisecond: number }} parts
 * @returns {number}
 */
export function fromLocal(parts) {
  const { year, month, millisecond } = parts;
  const offsetYear = year >= 0 && year <= 99 ? year : year - 1900;
  if (!hostInts(offsetYear, month, parts.day, parts.hour, parts.minute, parts.second)) return Err(DateOutOfRange);
  const second = parts.second + Math.floor(millisecond / 1000);
  const minute = parts.minute + Math.floor(second / 60);
  const hour = parts.hour + Math.floor(minute / 60);
  const day = parts.day + Math.floor(hour / 24);
  if (!hostInts(day)) return Err(DateOutOfRange);
  const near = nearYear(year, month);
  const ms = new Date(
    near.year,
    near.month,
    day + near.days,
    within(hour, 24),
    within(minute, 60),
    within(second, 60),
    within(millisecond, 1000),
  ).getTime();
  // `NaN` is how the host reports an instant outside its range.
  return Number.isNaN(ms) ? Err(DateOutOfRange) : Ok(ms);
}

/** @param {number} ms */
function d(ms) {
  return new Date(ms);
}

/** @param {number} ms @returns {number} */
export function getFullYear(ms) {
  return d(ms).getFullYear();
}
/** @param {number} ms @returns {number} */
export function getMonth(ms) {
  return d(ms).getMonth();
}
/** @param {number} ms @returns {number} */
export function getDate(ms) {
  return d(ms).getDate();
}
/** @param {number} ms @returns {number} */
export function getDay(ms) {
  return d(ms).getDay();
}
/** @param {number} ms @returns {number} */
export function getHours(ms) {
  return d(ms).getHours();
}
/** @param {number} ms @returns {number} */
export function getMinutes(ms) {
  return d(ms).getMinutes();
}
/** @param {number} ms @returns {number} */
export function getSeconds(ms) {
  return d(ms).getSeconds();
}
/** @param {number} ms @returns {number} */
export function getMilliseconds(ms) {
  return d(ms).getMilliseconds();
}

/** @param {number} ms @returns {number} */
export function getUTCFullYear(ms) {
  return d(ms).getUTCFullYear();
}
/** @param {number} ms @returns {number} */
export function getUTCMonth(ms) {
  return d(ms).getUTCMonth();
}
/** @param {number} ms @returns {number} */
export function getUTCDate(ms) {
  return d(ms).getUTCDate();
}
/** @param {number} ms @returns {number} */
export function getUTCDay(ms) {
  return d(ms).getUTCDay();
}
/** @param {number} ms @returns {number} */
export function getUTCHours(ms) {
  return d(ms).getUTCHours();
}
/** @param {number} ms @returns {number} */
export function getUTCMinutes(ms) {
  return d(ms).getUTCMinutes();
}
/** @param {number} ms @returns {number} */
export function getUTCSeconds(ms) {
  return d(ms).getUTCSeconds();
}
/** @param {number} ms @returns {number} */
export function getUTCMilliseconds(ms) {
  return d(ms).getUTCMilliseconds();
}

export function localParts(ms) {
  const date = d(ms);
  return freeze({
    year: date.getFullYear(),
    month: date.getMonth(),
    day: date.getDate(),
    weekday: date.getDay(),
    hour: date.getHours(),
    minute: date.getMinutes(),
    second: date.getSeconds(),
    millisecond: date.getMilliseconds(),
  });
}

export function utcParts(ms) {
  const date = d(ms);
  return freeze({
    year: date.getUTCFullYear(),
    month: date.getUTCMonth(),
    day: date.getUTCDate(),
    weekday: date.getUTCDay(),
    hour: date.getUTCHours(),
    minute: date.getUTCMinutes(),
    second: date.getUTCSeconds(),
    millisecond: date.getUTCMilliseconds(),
  });
}

/** @param {number} ms @returns {number} */
export function getTimezoneOffset(ms) {
  return d(ms).getTimezoneOffset();
}

/** @param {number} ms @returns {string} */
export function toISOString(ms) {
  return d(ms).toISOString();
}
/** @param {number} ms @returns {string} */
export function toUTCString(ms) {
  return d(ms).toUTCString();
}
/** @param {number} ms @returns {string} */
export function toString(ms) {
  return d(ms).toString();
}
/** @param {number} ms @returns {string} */
export function toDateString(ms) {
  return d(ms).toDateString();
}
/** @param {number} ms @returns {string} */
export function toTimeString(ms) {
  return d(ms).toTimeString();
}
