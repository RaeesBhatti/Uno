export type Pair =
  | Some(a: Int, b: Int)

export type Twin =
  | Ok(a: Int, b: Int)

export function makePair(): Pair {
  return Some(a: 1, b: 42)
}

export function pairB(x: Pair): Int {
  return x.b
}

export function makeTwin(): Twin {
  return Ok(a: 1, b: 42)
}

export function twinB(x: Twin): Int {
  return x.b
}
