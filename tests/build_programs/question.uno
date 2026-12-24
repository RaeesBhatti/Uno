import "uno:log"

type TestFailure =
  | TestFailure(message: String)

type Fail =
  | Nope
  | ArithFail

type Switch =
  | On
  | Off

function mayFail(flag: Switch): Result<Int, Fail> {
  if (flag == On) {
    return Ok(42)
  }

  return Err(Nope)
}

function pipeline(flag: Switch): Result<Int, Fail> {
  let x = try mayFail(flag)
  return match x + 1 {
    Ok(v) => Ok(v),
    Err(_) => {
      produce Err(ArithFail)
    },
  }
}

function checks(): Result<Int, TestFailure> {
  match pipeline(flag: On) {
    Ok(n) => {
      if (!(n == 43)) {
        try Err(TestFailure(message: "assertion failed"))
      }
      produce void
    },
    Err(e) => try Err(TestFailure(message: "expected Ok: " + inspect(e))),
  }
  match pipeline(flag: Off) {
    Ok(v) => try Err(TestFailure(message: "expected Err: " + inspect(v))),
    Err(e) => {
      if (!(e == Nope)) {
        try Err(TestFailure(message: "assertion failed"))
      }
      produce void
    },
  }
  log.info(message: "question ok")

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
