import "uno:list"
import { Keep, Drop } from "uno:core"
import "uno:log"

export function main(): Result<Int, ArithError> {
  let xs = [1, 2, 3, 4, 5]
  let doubled = xs |> list.map(transform: (n) => n * 2)
  let doubledOk = doubled
    |> list.map(
      transform: (
        r,
      ) => match r {
        Ok(m) => m,
        Err(_) => {
          produce 0
        },
      },
    )
  let evens = doubledOk
    |> list.filter(
      where: (
        n,
      ) => match n % 4 {
        Ok(r) => r == 0 ? Keep : Drop,
        Err(_) => {
          produce Drop
        },
      },
    )
  let len = try list.length(of: evens)
  if (!(len == 2)) {
    log.error(message: "assertion failed")
    return Ok(1)
  }

  log.info(message: "list map ok")
  return Ok(0)
}
