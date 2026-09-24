type ParseFailure = | ParseFailure

function result(seed: Int): Result<Int, ParseFailure> {
  return match seed + 42 {
    Ok(value) => Ok(value),
    Err(_) => Err(ParseFailure),
  }
}

export function main(): Int {
  return match result(seed: 0) {
    Some(value) => value,
    None => 0,
  }
}
