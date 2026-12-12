import "uno:list" as list

type Fail =
  | Failed
  | Other

function parse(value: Int): Result<Int, Fail> {
  if (value > 1) {
    return Err(Failed)
  }

  return Ok(value)
}

export function main(): Result<Int, Fail> {
  let results = list.map(over: [1, 2], transform: (value: Int) => Ok(try parse(value)))
  return match results | [first, ..._] => first | [] => Ok(0)
}
