type FnBox<T> =
  | FnBox(apply: (x: T) => T)

type Switch =
  | On
  | Off

function makeBox<T>(flag: Switch): FnBox<T> {
  return flag == On ? FnBox(apply: (x: T) => x) : FnBox(apply: (x: T) => x)
}

export function main(): Int {
  let box = makeBox(flag: On)
  return box.apply(x: 1)
}
