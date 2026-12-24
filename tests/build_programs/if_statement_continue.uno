// A non-tail if is a statement context: its branches run for effect and
// execution must continue with the following expression.

type Switch =
  | On
  | Off

function check(value: Int): void {
  if (value < 0) {
    return panic("negative branch value")
  }
  return void
}

function afterBranch(condition: Switch): Int {
  if (condition == On) {
    check(value: 1)
  } else {
    check(value: 2)
  }
  return 7
}

export function main(): Int {
  if (afterBranch(condition: On) != 7) {
    return 1
  }
  if (afterBranch(condition: Off) != 7) {
    return 2
  }
  return 0
}
