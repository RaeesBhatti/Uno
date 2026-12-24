type Switch =
  | On
  | Off

function makeId<T>(flag: Switch): (x: T) => T {
  return flag == On ? (x: T) => x : ((x: T) => x)
}

export function main(): Int {
  let f = makeId(flag: On)
  return f(x: 1)
}
