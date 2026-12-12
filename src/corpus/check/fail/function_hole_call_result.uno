function makeId<T>(flag: Bool): (x: T) => T {
  return flag ? (x: T) => x : ((x: T) => x)
}

export function main(): Int {
  let f = makeId(flag: true)
  return f(x: 1)
}
