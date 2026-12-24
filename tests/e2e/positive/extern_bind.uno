// Extern signatures typecheck and emit as import binds (R-M7 e2e).
// `shim.js` beside this file is copied/available for node via the e2e out dir.
import "uno:log"

type TestFailure = TestFailure(message: String)

extern "./shim.js" {
  function identity(of: Int): Int
}

type Source =
  | Foreign
  | Native

function doubleLocal(of: Int): Result<Int, ArithError> {
  return of * 2
}

// Keep identity in the module surface so emit includes the extern import.
function maybe(useForeign: Source, n: Int): Result<Int, ArithError> {
  if (useForeign == Foreign) {
    return Ok(identity(of: n))
  }

  return doubleLocal(of: n)
}

function checks(): Result<Int, TestFailure> {
  if (!match maybe(useForeign: Native, n: 21) {
    Ok(v) => v == 42,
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
