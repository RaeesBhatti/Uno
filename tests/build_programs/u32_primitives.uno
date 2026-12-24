import "uno:u32" as u32
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let all = match u32.fromInt(of: 4294967295) {
    Ok(value) => value,
    Err(_) => try Err(TestFailure(message: "U32 fixture constant 1")),
  }
  let one = match u32.fromInt(of: 1) {
    Ok(value) => value,
    Err(_) => try Err(TestFailure(message: "U32 fixture constant 2")),
  }
  let wrapped = u32.wrappingAdd(left: all, right: one)
  let rotated = u32.rotateRight(of: one, by: 1)
  let expected = match u32.fromInt(of: 2147483648) {
    Ok(value) => value,
    Err(_) => try Err(TestFailure(message: "U32 fixture constant 3")),
  }
  if (u32.toInt(of: wrapped) == 0
    && u32.eq(left: rotated, right: expected)
    && u32.toInt(of: u32.bitNot(of: all)) == 0) {
    return Ok(0)
  }
  return Ok(4)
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
