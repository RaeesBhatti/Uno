function score(count: Int): Int {
  let flag = count == 0 ? None : Some(count > 1)
  return match flag | Some(true) => 1 | Some(false) => 0
}

export function main(): Int {
  return score(count: 0)
}
