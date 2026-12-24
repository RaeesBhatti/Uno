function chooseLeft(left: Int, right: Int): Int {
  return left > right ? left : right
}

export function main(): Int {
  let left = 10
  let right = 3
  let actual = chooseLeft(right, left)
  if (actual != 10) {
    return 1
  }

  return 0
}
