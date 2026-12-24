import "uno:log"

type TestFailure = TestFailure(message: String)

type Plan =
  | Free
  | Pro(seats: Int)

function seatsOf(p: Plan): Int {
  return match p {
    Free => 0,
    Pro(seats) => seats,
  }
}

function checks(): Result<Int, TestFailure> {
  if (!(seatsOf(p: Free) == 0)) {
    try Err(TestFailure(message: "assertion failed"))
  }

  if (!(seatsOf(p: Pro(seats: 5)) == 5)) {
    try Err(TestFailure(message: "assertion failed"))
  }

  log.info(message: "adt match ok")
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
