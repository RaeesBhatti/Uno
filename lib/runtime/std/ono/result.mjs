import { Ok, Err, isOk, isErr } from "../../ono_runtime.mjs";

export function map(of, transform) {
  if (isErr(of)) return of;
  return Ok(transform(of.value));
}

export function mapErr(of, to) {
  if (isOk(of)) return of;
  return Err(to(of.value));
}
