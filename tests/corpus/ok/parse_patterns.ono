// Patterns via match arms and block lets inside a function.
function demo(x: Option<Int>, r: { a: Int, b: Int }, xs: List<Int>): Int {
  let { a, b } = r
  let User(name, age) = getUser()

  return match xs {
    [head, ...rest] => head,
    [only] => only,
    [h, t] => h,
    [] => 0,
    many => many,
  }

  return match x {
    Some(v) if v > 0 => v,
    Some(v) => 0 - v,
    None => a + b,
    Free => 0,
    Point(x: px, y: py) => px + py,
    many as m => m,
    _ => 0,
  }
}
