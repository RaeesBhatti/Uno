type Fail =
  | Boom
  | Bust

function parse(count: Int): Result<Option<Bool>, Fail> {
  return count == 0 ? Err(Boom) : count == 1 ? Err(Bust) : Ok(Some(count > 2))
}

function score(count: Int): Int {
  return match parse(count) | Ok(Some(true)) => 1 | Ok(None) => 2 | Err(Boom) => 3 | Err(Bust) => 4
}

export function main(): Int {
  return score(count: 2)
}
