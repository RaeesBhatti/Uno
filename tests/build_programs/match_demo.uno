import "uno:log"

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
function checkList(xs: List<Int>): void {
  return match xs {
    [] => {
      log.info(message: "empty")
      produce void
    },
    [x, ...rest] => {
      if (!(x == 1)) {
        panic("assertion failed")
      }

      if (!match listLength(of: rest) {
        Ok(n) => n == 2,
        Err(_) => {
          produce false
        },
      }) {
        panic("assertion failed")
      }

      produce void
    },
  }
}

export function main(): Int {
  if (!(describe(of: None) == "none")) {
    panic("assertion failed")
  }

  if (!(describe(of: Some(0)) == "zero")) {
    panic("assertion failed")
  }

  if (!(describe(of: Some(3)) == "other")) {
    panic("assertion failed")
  }

  checkList(xs: [1, 2, 3])
  log.info(message: "match ok")

  return 0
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
