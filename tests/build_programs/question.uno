import "uno:log"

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

export function main(): Int {
  match pipeline(flag: On) {
    Ok(n) => {
      if (!(n == 43)) {
        panic("assertion failed")
      }

      produce void
    },
    Err(e) => panic("expected Ok: " + inspect(e)),
  }
  match pipeline(flag: Off) {
    Ok(v) => panic("expected Err: " + inspect(v)),
    Err(e) => {
      if (!(e == Nope)) {
        panic("assertion failed")
      }

      produce void
    },
  }
  log.info(message: "question ok")

  return 0
}
