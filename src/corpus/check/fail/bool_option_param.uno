function label(enabled: Option<Bool>): Int {
  return match enabled | Some(true) => 1 | Some(false) => 2 | None => 0
}

export function main(): Int {
  return label(enabled: None)
}
