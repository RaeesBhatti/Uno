import { Ok, Err, nullaryCtor } from "../ono_runtime.mjs";

// DivisionByZero is a nullary ADT token (R-NO-PROP / R-ALIGN-9).
export const DivisionByZero = nullaryCtor("DivisionByZero");
export const divisionByZero = DivisionByZero;

export function toString(of) {
  return String(of);
}

export function toFloat(of) {
  return of;
}

export function dividedBy(of, by) {
  if (by === 0) return Err(divisionByZero);
  const r = of / by;
  const t = r < 0 ? Math.ceil(r) : Math.floor(r);
  return Ok(t);
}

export function compare(left, right) {
  if (left < right) return -1;
  if (left > right) return 1;
  return 0;
}
