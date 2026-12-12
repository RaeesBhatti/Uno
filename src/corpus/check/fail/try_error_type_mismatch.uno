type Alpha =
  | AlphaBad
  | AlphaWorse

type Beta =
  | BetaBad
  | BetaWorse

function first(seed: Int): Result<Int, Alpha> {
  if (seed > 3) {
    return Err(AlphaBad)
  }

  return Ok(seed)
}

export function main(): Result<Int, Beta> {
  let value = try first(seed: 5)
  return Ok(value)
}
