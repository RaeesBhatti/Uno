import "uno:log"
import "uno:asyncresult"

type Fail =
  | NonPositive
  | ArithFail

async function work(of: Int): AsyncResult<Int, Fail> {
  if (of > 0) {
    return match of * 2 {
      Ok(n) => Ok(n),
      Err(_) => {
        produce Err(ArithFail)
      },
    }
  }

  return Err(NonPositive)
}

export async function main(): AsyncResult<Int, Fail> {
  let r = await work(of: 21)
  let n = try r
  if (!(n == 42)) {
    log.error(message: "assertion failed")
    return Ok(1)
  }

  log.info(message: "async task ok")
  return Ok(0)
}
