type Person =
  | Person(name: String, alias: Option<String>)

function nested(value: Option<Result<Int, String>>): Int {
  return match value {
    Some(Ok(number)) if number > 0 => {
      if (number == 42) {
        let label = "selected"
        produce label == "selected" ? number : 0
      }

      let label = "other"
      produce label == "other" ? number : 0
    },
    Some(Err(_)) => 2,
    _ => 3,
  }
}

function produced(value: Option<Int>): Int {
  return match value {
    Some(number) => {
      produce number == 42 ? number : 0
    },
    None => 0,
  }
}

function projected(value: Option<Person>): String {
  return value?.alias ?? (value?.name ?? "missing")
}

export function main(): Int {
  let nestedValue = nested(value: Some(Ok(42)))
  let producedValue = produced(value: Some(42))
  let name = projected(value: Some(Person(name: "Ada", alias: None)))
  if (nestedValue == 42 && producedValue == 42 && name == "Ada") {
    return 0
  }

  return 1
}
