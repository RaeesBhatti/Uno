import "uno:log"

type Fail =
  | Nope
  | ArithFail

function mayFail(flag: Bool): Result<Int, Fail> {
  if (flag) {
    return Ok(42)
  }

  return Err(Nope)
}

function pipeline(flag: Bool): Result<Int, Fail> {
  let x = try mayFail(flag)
  return match x + 1 {
    Ok(v) => Ok(v),
    Err(e) => {
      e
      produce Err(ArithFail)
    },
  }
}

export function main(): Int {
  match pipeline(flag: true) {
    Ok(n) => {
      if (!(n == 43)) {
        panic("assertion failed")
      }

      produce 0
    },
    Err(e) => panic("expected Ok: " + inspect(e)),
  }
  match pipeline(flag: false) {
    Ok(v) => panic("expected Err: " + inspect(v)),
    Err(e) => {
      if (!(e == Nope)) {
        panic("assertion failed")
      }

      produce 0
    },
  }
  log.info(message: "question ok")

  return 0
}
