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
    io.eprint(message: "sum expected 15")
    return Ok(1)
  }

  let doubled = xs |> list.map(transform: (n) => match n * 2 {
    Ok(v) => v,
    Err(_) => 0,
  })
  let len = try list.length(of: doubled)
  if (!(len == 5)) {
    io.eprint(message: "len")
    return Ok(1)
  }

  io.print(message: "list_fold ok " + int.toString(of: sum))
  return Ok(0)
}
