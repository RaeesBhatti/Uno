// Pipeline illustration (no timer/DOM — pure list/option).
import "uno:list"
import { Keep, Drop } from "uno:core"

function doubleHead(of: List<Int>): Option<Int> {
  return match list.head(of) {
    None => None,
    Some(n) => match n * 2 {
      Ok(m) => Some(m),
      Err(_) => {
        produce None
      },
    },
  }
}

function wrapper(): Option<Int> {
  let users = [1, 2, 3]
    |> list.map(transform: (n) => n + 1)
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
    |> list.filter(where: (n) => n > 2 ? Keep : Drop)

  return doubleHead(of: users)
}
