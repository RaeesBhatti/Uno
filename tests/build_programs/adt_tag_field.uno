// A user field named tag must coexist with the backend's ADT identity.
import "uno:log"

type TestFailure = TestFailure(message: String)

type Tagged = WithoutTag | Tagged(tag: String, constructor: String)

function createTagged(tag: String, constructor: String): Tagged {
  return Tagged(tag: tag, constructor: constructor)
}

function checks(): Result<Int, TestFailure> {
  let value = createTagged(tag: "user value", constructor: "ordinary data")
  let projected = match value {
    Tagged(tag: text, constructor: constructorValue) => if (constructorValue == "ordinary data") {
      produce text
    } else {
      produce try Err(TestFailure(message: "constructor field changed its value"))
    },
    WithoutTag => try Err(TestFailure(message: "the tagged value changed constructor")),
  }
  if (projected != "user value") {
    return Ok(1)
  }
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
