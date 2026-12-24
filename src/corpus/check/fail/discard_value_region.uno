// E0423: only the `produce` of a value block is its value.
function count(from: Int): Int {
  return from
}

export function main(): Int {
  let answer = {
    count(from: 1)
    produce 0
  }
  return answer
}
