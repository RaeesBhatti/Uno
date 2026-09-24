// A non-tail if is a statement context: its branch value is discarded and
// execution must continue with the following expression.

function identity(value: Int): Int {
  return value
}

function afterBranch(condition: Bool): Int {
  if (condition) {
    identity(value: 1)
  } else {
    identity(value: 2)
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
