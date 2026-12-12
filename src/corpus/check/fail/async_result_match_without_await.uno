type Fail =
  | Failed
  | Other

async function compute(seed: Int): AsyncResult<Int, Fail> {
  if (seed > 100) {
    return Err(Failed)
  }

  return Ok(seed)
}

export function main(): Int {
  return match compute(seed: 5) | Ok(value) => value | Err(_) => 0
}
