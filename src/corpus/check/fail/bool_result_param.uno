type Failure =
  | Failure(code: Int)

function label(outcome: Result<Bool, Failure>): Int {
  return match outcome | Ok(true) => 1 | Ok(false) => 2 | Err(Failure(code)) => code
}

export function main(): Int {
  return label(outcome: Err(Failure(code: 0)))
}
