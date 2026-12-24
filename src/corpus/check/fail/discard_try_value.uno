// E0423: `try` handles the failure, but the success value is still dropped.
type Failure = Failure(message: String)

function save(value: Int): Result<Int, Failure> {
  return value == 0 ? Err(Failure(message: "nothing to save")) : Ok(value)
}

export function main(): Result<Int, Failure> {
  try save(value: 1)
  return Ok(0)
}
