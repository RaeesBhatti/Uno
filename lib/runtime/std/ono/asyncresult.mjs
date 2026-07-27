import { Ok, Err } from "../../ono_runtime.mjs";

// AsyncResult = Promise resolving to Result-shaped value (R-M6-1). Never rejects for
// domain errors; rejection is treated as a language-level failure.

export function map(of, transform) {
  return of.then((r) => {
    if (r.tag === "Err") return r;
    return Ok(transform(r.value));
  });
}

export function mapErr(of, to) {
  return of.then((r) => {
    if (r.tag === "Ok") return r;
    return Err(to(r.value));
  });
}
