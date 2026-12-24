import "file:./userid.uno"
import { type UserId } from "file:./userid.uno"
import "uno:log"

type TestFailure =
  | TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let x = userid.wrap(of: 1)
  if (!(userid.unwrap(of: x) == 1)) {
    try Err(TestFailure(message: "assertion failed"))
  }
  log.info(message: "abs ok")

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
