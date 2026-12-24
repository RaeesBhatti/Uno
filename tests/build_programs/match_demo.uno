import "uno:log"

type TestFailure = TestFailure(message: String)

export function describe(of: Option<Int>): String {
  return match of {
    None => "none",
    Some(0) => "zero",
    Some(_) => {
      produce "other"
    },
  }
}

/// Match a list parameter (not a const literal) so arms stay live under R-FLOW-DEAD.
function checkList(xs: List<Int>): Result<void, TestFailure> {
  return Ok(match xs {
    [] => {
      log.info(message: "empty")
      produce void
    },
    [x, ...rest] => {
      if (!(x == 1)) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!match listLength(of: rest) {
        Ok(n) => n == 2,
        Err(_) => {
          produce false
        },
      }) {
        try Err(TestFailure(message: "assertion failed"))
      }

      produce void
    },
  })
}

function checks(): Result<Int, TestFailure> {
  if (!(describe(of: None) == "none")) {
    try Err(TestFailure(message: "assertion failed"))
  }

  if (!(describe(of: Some(0)) == "zero")) {
    try Err(TestFailure(message: "assertion failed"))
  }

  if (!(describe(of: Some(3)) == "other")) {
    try Err(TestFailure(message: "assertion failed"))
  }

  try checkList(xs: [1, 2, 3])
  log.info(message: "match ok")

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

function listLength(of: List<Int>): Result<Int, ArithError> {
  return match of {
    [] => Ok(0),
    [_, ...rest] => {
      let n = try listLength(of: rest)

      produce 1 + n
    },
  }
}
