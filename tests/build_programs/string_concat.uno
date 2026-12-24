// §4.3 String + String concatenation (operator form).

import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let msg = "hello" + " " + "world"
  if (!(msg == "hello world")) {
    try Err(TestFailure(message: "assertion failed"))
  }

  let name = "Uno"
  if (!("hi " + name + "!" == "hi Uno!")) {
    try Err(TestFailure(message: "assertion failed"))
  }

  // Int + yields Result (R-ARITH-RESULT)
  if (!match 1 + 2 {
    Ok(n) => n == 3,
    Err(_) => {
      produce false
    },
  }) {
    try Err(TestFailure(message: "assertion failed"))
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
