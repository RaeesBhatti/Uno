type Fail =
  | Boom
  | Bust

function score(result: Result<Option<Bool>, Fail>): Int {
  return match result | Ok(Some(true)) => 1 | Ok(None) => 2 | Err(Boom) => 3 | Err(Bust) => 4
}

export function main(): Int {
  return score(result: Ok(Some(false)))
}
