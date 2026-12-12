function id<T>(x: T): T {
  return x
}

function pass<T>(value: T): T {
  return value
}

export function main(): Int {
  let f = id |> pass
  return f(x: 1)
}
