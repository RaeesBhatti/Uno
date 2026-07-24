import { Less, Equal, Greater } from "./core.mjs";

export function length(of) {
  return Array.from(of).length;
}

export function utf16Length(of) {
  return of.length;
}

export function slice(of, from, to) {
  const chars = Array.from(of);
  return chars.slice(from, to).join("");
}

export function compare(left, right) {
  if (left < right) return Less;
  if (left > right) return Greater;
  return Equal;
}

export function concat(left, right) {
  return left + right;
}

export function add(left, right) {
  return left + right;
}

export function eq(left, right) {
  return left === right;
}

export function lt(left, right) {
  return left < right;
}

export function le(left, right) {
  return left <= right;
}

export function gt(left, right) {
  return left > right;
}

export function ge(left, right) {
  return left >= right;
}

export function toString(of) {
  return of;
}
