// Trailing commas in each list form (R-M2-14).
import { type A, B } from "mod"

type Point = { x: Int, y: Int }

type Shape =
  | Circle(radius: Float)
  | Rect(w: Float, h: Float)

type Pair<A, B> = { first: A, second: B }

type Maybe2 =
  | Some2(Int)
  | None2

function f(x: Int, y: Int): Int {
  let xs = [1, 2, 3]
  let r = { a: 1, b: 2 }
  let g = (a, b) => a

  return match xs {
    [h, t] => h,
    [only] => only,
    _ => 0,
  }
}
