type Reading =
  | Missing
  | Switched(Bool)

function code(reading: Reading): Int {
  return match reading | Missing => 0 | Switched(_) => 1
}

export function main(): Int {
  return code(reading: Missing)
}
