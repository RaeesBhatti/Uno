function makeId<T>(flag: Bool): (x: T) => T {
  return flag ? (x: T) => x : ((x: T) => x)
}

function maybe(): Option<(x: Int) => Int> {
  return Some(makeId(flag: true))
}

export function main(): Int {
  return match maybe() | Some(f) => f(x: 47) | None => 0
}
