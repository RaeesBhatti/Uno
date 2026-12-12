type Fail =
  | Failed
  | Other

async function compute(seed: Int): AsyncResult<Int, Fail> {
  if (seed > 100) {
    return Err(Failed)
  }

  return Ok(seed)
}

function syncUse(seed: Int): Result<Int, Fail> {
  let result = await compute(seed)
  return result
}

export function main(): Int {
  return match syncUse(seed: 1) | Ok(value) => value | Err(_) => 0
}
