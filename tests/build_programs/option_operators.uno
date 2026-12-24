type Person = Person(name: String, nickname: Option<String>)

function identity(of: Int): Int {
  return of
}

function keepOptional(of: Int): Option<Int> {
  return Some(of)
}

function failString(unit: void): String {
  unit
  return panic("coalesce fallback was evaluated eagerly")
}

function failInt(of: Int): Int {
  return panic("optional pipeline stage was evaluated for None: " + inspect(of))
}

function failOption(unit: void): Option<Int> {
  unit
  return panic("logical right operand was evaluated eagerly")
}

export function main(): Int {
  let present: Option<Person> = Some(Person(name: "Ada", nickname: Some("A")))
  let absent: Option<Person> = None
  let noInt: Option<Int> = None
  let noName: Option<String> = None
  let noNickname: Option<String> = None

  let name = present?.name ?? failString(unit: void)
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
    && (false && failOption(unit: void)) == false
    && (true || failOption(unit: void)) == true) {
    return 0
  }

  return panic("Option operator semantics are incorrect")
}
