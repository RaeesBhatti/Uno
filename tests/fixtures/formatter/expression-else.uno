function choose(condition: Bool): Int {
  let answer = if (condition) {
    let selected = 0
    produce selected
  } else {
    produce 1
  }
  return answer
}
export function main(): Int { return choose(condition: true) }
