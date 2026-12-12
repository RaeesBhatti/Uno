function pick(value: Int): Int {
  return value
}

function pick(value: String): Int {
  return value == "" ? 0 : 1
}

export function main(): Int {
  return pick(value: "")
}
