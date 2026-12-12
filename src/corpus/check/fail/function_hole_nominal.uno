type FnBox<T> =
  | FnBox(apply: (x: T) => T)

function makeBox<T>(flag: Bool): FnBox<T> {
  return flag ? FnBox(apply: (x: T) => x) : FnBox(apply: (x: T) => x)
}

export function main(): Int {
  let box = makeBox(flag: true)
  return box.apply(x: 1)
}
