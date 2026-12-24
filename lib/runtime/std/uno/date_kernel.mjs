// Host Date kernels for uno:time/date (portable across JS hosts).
// Epoch ms are signed integers — negative is pre-1970, matching JS Date.
import { Ok, Err, freeze, nullaryCtor } from "../../uno_runtime.mjs";

const DateOutOfRange = nullaryCtor("DateOutOfRange");

/** `NaN` is how the host reports an instant outside its range. */
function instant(ms) {
  return Number.isNaN(ms) ? Err(DateOutOfRange) : Ok(ms);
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
  return instant(Date.UTC(
    parts.year,
    parts.month,
    parts.day,
    parts.hour,
    parts.minute,
    parts.second,
    parts.millisecond,
  ));
}

/**
 * @param {{ year: number, month: number, day: number, hour: number, minute: number, second: number, millisecond: number }} parts
 * @returns {number}
 */
export function fromLocal(parts) {
  return instant(new Date(
    parts.year,
    parts.month,
    parts.day,
    parts.hour,
    parts.minute,
    parts.second,
    parts.millisecond,
  ).getTime());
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
