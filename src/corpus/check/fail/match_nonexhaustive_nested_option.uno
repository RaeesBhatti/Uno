function score(flag: Option<Bool>): Int {
  return match flag | Some(true) => 1 | Some(false) => 0
}

export function main(): Int {
  return score(flag: None)
}
