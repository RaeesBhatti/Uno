function inner(value: Int): Int { return value }
function outer(result: Int): Int { return result }
export function main(): Int {
  return outer(wrong: inner(wrong: 0))
}
