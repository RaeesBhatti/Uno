// std/bool — protocol methods for Bool.

export function toString(of) {
  return of ? "true" : "false";
}

export function toBool(of) {
  return of;
}

export function eq(left, right) {
  return left === right;
}
