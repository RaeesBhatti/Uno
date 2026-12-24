// E0423: a dropped `Result` hides its failure.
type Failure = Failure(message: String)

function save(value: Int): Result<Int, Failure> {
  return value == 0 ? Err(Failure(message: "nothing to save")) : Ok(value)
}

export function main(): Int {
  save(value: 0)
  return 0
}
