import "file:./left/item.uno" as left
import "file:./right/item.uno" as right
import "file:./left/Case.uno" as upper
import "file:./right/case.uno" as lower

export function main(): Int {
  if (left.value(unused: 0) != 11) {
    return 1
  }
  if (right.value(unused: 0) != 22) {
    return 2
  }
  if (upper.value(unused: 0) != 33) {
    return 3
  }
  if (lower.value(unused: 0) != 44) {
    return 4
  }
  return 0
}
