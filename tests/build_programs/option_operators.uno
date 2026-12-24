import "uno:log"

type TestFailure = TestFailure(message: String)

type Person = Person(name: String, nickname: Option<String>)

function identity(of: Int): Int {
  return of
}

function keepOptional(of: Int): Option<Int> {
  return Some(of)
}

function failString(unit: void): Result<String, TestFailure> {
  unit
  return Err(TestFailure(message: "coalesce fallback was evaluated eagerly"))
}

function failInt(of: Int): Result<Int, TestFailure> {
  return Err(TestFailure(message: "optional pipeline stage was evaluated for None: " + inspect(of)))
}

function failOption(unit: void): Result<Option<Int>, TestFailure> {
  unit
  return Err(TestFailure(message: "logical right operand was evaluated eagerly"))
}

function checks(): Result<Int, TestFailure> {
  let present: Option<Person> = Some(Person(name: "Ada", nickname: Some("A")))
  let absent: Option<Person> = None
  let noInt: Option<Int> = None
  let noName: Option<String> = None
  let noNickname: Option<String> = None

  let name = present?.name ?? try failString(unit: void)
  let nickname = present?.nickname ?? "missing"
  let absentName = absent?.name ?? "none"
  let piped = Some(7) |?> identity
  let flattened = Some(8) |?> keepOptional
  let skipped = noInt |?> failInt
  let rightAssociative = noName ?? noNickname ?? "right"

  if (name == "Ada"
    && nickname == "A"
    && absentName == "none"
    && piped == Some(7)
    && flattened == Some(8)
    && skipped == None
    && rightAssociative == "right"
    && (false && (try failOption(unit: void))) == false
    && (true || (try failOption(unit: void))) == true) {
    return Ok(0)
  }

  return Err(TestFailure(message: "Option operator semantics are incorrect"))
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
