// Rebinding names may change register order, never source evaluation order.
import "uno:log"

type TestFailure = TestFailure(message: String)

function first(): Result<String, TestFailure> { return Err(TestFailure(message: "SOURCE_FIRST")) }
function last(): Result<String, TestFailure> { return Err(TestFailure(message: "SOURCE_LAST")) }

function combine(first: String, last: String): String { return first + last }

function checks(): Result<Int, TestFailure> {
  let reference = combine
  let result = reference(last: try last(), first: try first())
  return Ok(if (result == "unreachable") { produce 0 } else { produce 1 })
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
