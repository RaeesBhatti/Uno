import { Ok, Err } from "../ono_runtime.mjs";

export function map(of, transform) {
  if (of.tag === "Err") return of;
  return Ok(transform(of.value));
}

export function mapErr(of, to) {
  if (of.tag === "Ok") return of;
  return Err(to(of.value));
}

export function isOk(of) {
  return of.tag === "Ok";
}
