function choose(condition: Int): Int {
  let answer = if (condition > 0) {
    let selected = 0
    produce selected
  } else {
    produce 1
  }
  return answer
}
export function main(): Int { return choose(condition: 1) }
