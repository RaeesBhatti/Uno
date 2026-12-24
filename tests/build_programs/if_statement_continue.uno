// A non-tail if is a statement context: its branches run for effect and
// execution must continue with the following expression.

import "uno:log"

type TestFailure = TestFailure(message: String)

type Switch =
  | On
  | Off

function check(value: Int): Result<void, TestFailure> {
  if (value < 0) {
    return Err(TestFailure(message: "negative branch value"))
  }
  return Ok(void)
}

function afterBranch(condition: Switch): Result<Int, TestFailure> {
  if (condition == On) {
    try check(value: 1)
  } else {
    try check(value: 2)
  }
  return Ok(7)
}

function checks(): Result<Int, TestFailure> {
  if ((try afterBranch(condition: On)) != 7) {
    return Ok(1)
  }
  if ((try afterBranch(condition: Off)) != 7) {
    return Ok(2)
  }
  return Ok(0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
