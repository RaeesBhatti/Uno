// Portable list folding in a POSIX executable.
import "uno:list"
import "uno:int"
import "posix:io"

export function main(): Result<Int, ArithError> {
  let xs = [1, 2, 3, 4, 5]
  let sum = list.fold(
    over: xs,
    from: 0,
    with: (acc, n) => match acc + n {
      Ok(v) => v,
      Err(_) => acc,
    },
  )
  if (!(sum == 15)) {
    panic("sum expected 15")
  }

  let doubled = xs |> list.map(transform: (n) => match n * 2 {
    Ok(v) => v,
    Err(_) => 0,
  })
  let len = try list.length(of: doubled)
  if (!(len == 5)) {
    panic("len")
  }

  io.print(message: "list_fold ok " + int.toString(of: sum))
  return Ok(0)
}
