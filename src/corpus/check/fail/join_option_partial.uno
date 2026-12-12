function show(text: Option<String>): Option<String> {
  return text
}

function pick(flag: Bool): Option<String> {
  let value = flag ? None : Some(1)
  return show(text: value)
}

export function main(): Int {
  return match pick(flag: true) | Some(_) => 1 | None => 0
}
