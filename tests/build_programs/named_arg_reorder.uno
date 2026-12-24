import "uno:list"
import "uno:log"

type TestFailure = TestFailure(message: String)

type ReservedField = ReservedField(arguments: Int)

function select(first: Int, second: Int): Int {
  return second == 0 ? first : second
}

function checks(): Result<Int, TestFailure> {
  let chosen = select(second: 0, first: 42)
  let values = list.append(onto: [1], item: 2)
  let ReservedField(arguments) = ReservedField(arguments: 7)
  return Ok(if (chosen == 42 && values == [1, 2] && arguments == 7) {
    produce 0
  } else {
    produce try Err(TestFailure(message: "named arguments were emitted in source order"))
  })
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
