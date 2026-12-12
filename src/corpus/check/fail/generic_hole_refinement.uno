type Stack<T> =
  | Empty
  | Top(value: T)

function push<T>(stack: Stack<T>, value: T): Stack<T> {
  return match stack | Empty => Top(value) | Top(value: _) => Top(value)
}

export function main(): Int {
  let items: Stack<String> = push(stack: Empty, value: 41)
  return match items | Empty => 0 | Top(value: _) => 1
}
