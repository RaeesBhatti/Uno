type Handler =
  | Handler(run: (value: Int) => Int)

export function main(): Int {
  let left = Handler(run: (value: Int) => value)
  let right = Handler(run: (value: Int) => value)

  return left == right ? 1 : 0
}
