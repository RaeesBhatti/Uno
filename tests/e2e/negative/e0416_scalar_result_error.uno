// R-RESULT-ERR: Result error type must not be a language scalar.
function f(): Result<Int, String> {
  return Ok(0)
}
