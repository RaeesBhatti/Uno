type Fail =
  | Failed
  | Other

export function main(): Result<Int, Fail> {
  let seed = 4
  let value = try seed

  return Ok(value)
}
