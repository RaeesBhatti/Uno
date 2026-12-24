// A non-tail if is a statement context: its branches run for effect and
// execution must continue with the following expression.

function check(value: Int): void {
  if (value < 0) {
    return panic("negative branch value")
  }
  return void
}

function afterBranch(condition: Bool): Int {
  if (condition) {
    check(value: 1)
  } else {
    check(value: 2)
  }
  return 7
}

export function main(): Int {
  if (afterBranch(condition: true) != 7) {
    return 1
  }
  if (afterBranch(condition: false) != 7) {
    return 2
  }
  return 0
}
