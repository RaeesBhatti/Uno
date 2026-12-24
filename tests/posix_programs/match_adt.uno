// ADT matching in a POSIX executable.
import "posix:io"
import "uno:string"

export type Shape =
  | Circle(radius: Int)
  | Rect(w: Int, h: Int)

export function area(of: Shape): Result<Int, ArithError> {
  return match of {
    Circle(radius) => radius * radius,
    Rect(w, h) => w * h,
  }
}

export function main(): Result<Int, ArithError> {
  let a = try area(of: Circle(radius: 3))
  let b = try area(of: Rect(w: 4, h: 5))
  if (!(a == 9)) {
    io.eprint(message: "circle")
    return Ok(1)
  }

  if (!(b == 20)) {
    io.eprint(message: "rect")
    return Ok(1)
  }

  io.print(message: "match_adt ok")
  return Ok(0)
}
