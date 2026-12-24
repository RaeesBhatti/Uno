function pick<A, A>(left: A, right: A): A {
  return inspect(right) == "" ? right : left
}

export function main(): Int {
  return pick(left: 1, right: 2)
}
