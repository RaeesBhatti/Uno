function ident<T>(x: T): T {
  return x
}

function choose<T>(a: T, b: T): T {
  return match [a, b] | [x, ..._] => x | [] => a
}

export function main(): Int {
  return choose(a: (x: Int) => x, b: ident)(x: 47)
}
