// Headless rest list pattern `[...rest]` is legal and parses.
let f = (
  v,
) => match v {
  [...rest] => rest,
  _ => v,
}

export function main(): Int {
  return inspect(f) == "" ? 1 : 0
}
