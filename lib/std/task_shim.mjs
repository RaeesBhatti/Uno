import { Ok, Err } from "../runtime/ono_runtime.mjs";

export function map(of, transform) {
  return Promise.resolve(of).then((r) => {
    if (r && r.tag === "Err") return r;
    return Ok(transform(r.value));
  });
}
export function mapErr(of, to) {
  return Promise.resolve(of).then((r) => {
    if (r && r.tag === "Ok") return r;
    return Err(to(r.value));
  });
}
