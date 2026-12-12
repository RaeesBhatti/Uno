type Fail =
  | Failed
  | Other

async function compute(seed: Int): AsyncResult<Int, Fail> {
  if (seed > 100) {
    return Err(Failed)
  }

  return Ok(seed)
}

function parse(seed: Int): Result<Int, Fail> {
  if (seed < 0) {
    return Err(Failed)
  }

  return Ok(seed)
}

async function total(seed: Int): AsyncResult<Int, Fail> {
  let a = try await compute(seed)
  let b = try parse(seed: a)

  return Ok(b)
}

export async function main(): AsyncResult<Int, Fail> {
  let value = try await total(seed: 1)
  return value == 1 ? Ok(0) : Err(Other)
}
