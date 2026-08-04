import { Ok, Err, isOk, isErr, setLabels } from "../../ono_runtime.mjs";

// AsyncResult = Promise resolving to Result-shaped value (R-M6-1). Never rejects for
// domain errors; rejection is treated as a language-level failure.

export function map(of, transform) {
  return of.then((r) => {
    if (isErr(r)) return r;
    return Ok(transform(r.value));
  });
}

export function mapErr(of, to) {
  return of.then((r) => {
    if (isOk(r)) return r;
    return Err(to(r.value));
  });
}

setLabels(map, ["of", "transform"]);
setLabels(mapErr, ["of", "to"]);
