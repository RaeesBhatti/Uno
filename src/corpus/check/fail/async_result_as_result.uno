type Fail =
  | Failed
  | Other

async function compute(seed: Int): AsyncResult<Int, Fail> {
  if (seed > 100) {
    return Err(Failed)
  }

  return Ok(seed)
}

function use(result: Result<Int, Fail>): Int {
  return match result | Ok(value) => value | Err(_) => 0
}

export function main(): Int {
  return use(result: compute(seed: 5))
}
