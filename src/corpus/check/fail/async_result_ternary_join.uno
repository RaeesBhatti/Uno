type Fail =
  | Failed
  | Other

async function compute(seed: Int): AsyncResult<Int, Fail> {
  if (seed > 100) {
    return Err(Failed)
  }

  return Ok(seed)
}

async function pick(seed: Int): AsyncResult<Int, Fail> {
  let picked = seed > 3 ? compute(seed) : Ok(4)
  return picked
}

export async function main(): AsyncResult<Int, Fail> {
  return await pick(seed: 4)
}
