function nestedChoice(value: Int): String {
  return value == 0 ? "zero" : value == 1 ? "one" : "other"
}

function matchedChoice(value: Option<String>): String {
  return match value | Some(text) => text | None => "missing"
}

export function main(): Int {
  let nested = nestedChoice(value: 2)
  let matched = matchedChoice(value: Some(nested + "!"))

  return nested == "other" && matched == "other!" ? 42 : 1
}
