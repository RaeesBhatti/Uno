type Switch =
  | On
  | Off

function show(text: Option<String>): Option<String> {
  return text
}

function pick(flag: Switch): Option<String> {
  let value = flag == On ? None : Some(1)
  return show(text: value)
}

export function main(): Int {
  return match pick(flag: On) | Some(_) => 1 | None => 0
}
