import "uno:log"

type TestFailure = TestFailure(message: String)

type Box = Box(value: Int)

function checks(): Result<Int, TestFailure> {
  let Box(value) = Box(value: 42)
  if (!(value == 42)) {
    try Err(TestFailure(message: "constructor let-pattern did not bind its payload"))
  }

  log.info(message: "let constructor pattern ok")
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
