import "uno:log"

type TestFailure = TestFailure(message: String)

function select(value: Int): Int {
  return match value {
    n if n > 8 => 42,
    _ => 0,
  }
}

function checks(): Result<Int, TestFailure> {
  let selected = select(value: 9)
  if (selected != 42) {
    try Err(TestFailure(message: "guarded match selected the wrong arm"))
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
