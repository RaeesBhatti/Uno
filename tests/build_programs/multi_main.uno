// Multi-file: helper.uno is imported via a path.
import "file:./helper.uno"
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  if (!match helper.double(of: 21) {
    Ok(n) => n == 42,
    Err(_) => {
      produce false
    },
  }) {
    try Err(TestFailure(message: "assertion failed"))
  }

  log.info(message: "multi ok")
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
