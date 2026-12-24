type Fail = | Fail

function f(): Int {
  let r: Result<Int, Fail> = Ok(1)
  return try r
}
