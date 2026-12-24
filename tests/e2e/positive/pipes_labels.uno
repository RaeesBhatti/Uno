import "uno:list"
import "uno:log"

function add(left: Int, right: Int): Result<Int, ArithError> {
  return left + right
}

export function main(): Result<Int, ArithError> {
  let xs = [1, 2, 3]
  let sum = try xs
    |> list.fold(
      from: Ok(0),
      with: (
        acc: Result<Int, ArithError>,
        n,
      ) => match acc {
        Err(e) => Err(e),
        Ok(a) => add(left: a, right: n),
      },
    )
  if (!(sum == 6)) {
    log.error(message: "assertion failed")
    return Ok(1)
  }

  log.info(message: "pipes labels ok")
  return Ok(0)
}
