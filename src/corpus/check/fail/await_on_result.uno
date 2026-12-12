type Fail =
  | Failed
  | Other

function parse(seed: Int): Result<Int, Fail> {
  return Ok(seed)
}

export async function main(): AsyncResult<Int, Fail> {
  let result = await parse(seed: 1)
  return result
}
