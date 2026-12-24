type Switch =
  | On
  | Off

function makeId<T>(flag: Switch): (x: T) => T {
  return flag == On ? (x: T) => x : ((x: T) => x)
}

function maybe(): Option<(x: Int) => Int> {
  return Some(makeId(flag: On))
}

export function main(): Int {
  return match maybe() | Some(f) => f(x: 47) | None => 0
}
