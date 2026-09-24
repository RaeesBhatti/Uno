type Fail = | Fail

function f(unused: Int): Int {
  unused
  let r: Result<Int, Fail> = Ok(1)
  return try r
}
