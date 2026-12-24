import "uno:text/builder" as textBuilder
import { Appended, LimitExceeded, InvalidUtf8 } from "uno:text/builder"
import "uno:log"

type TestFailure =
  | TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let =builder = match textBuilder.appendByte(
    builder: textBuilder.create(maximumBytes: 1, firstAllocationBytes: 2),
    byte: 255,
  ) {
    Appended(=ready) => ready,
    LimitExceeded(=atLimit) => {
      textBuilder.discard(builder: atLimit)
      produce try Err(TestFailure(message: "unexpected builder limit"))
    },
  }
  return Ok(textBuilder.finish(builder) == Err(InvalidUtf8) ? 0 : 2)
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
