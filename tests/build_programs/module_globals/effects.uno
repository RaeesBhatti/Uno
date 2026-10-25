export function tick(label: Int): Int {
  return label
}
export function calls(unused: Int): Int {
  return unused
}
extern "./counter.h" for posix implements {
  unoProbeTickValue as tick
  unoProbeCallsValue as calls
}
extern "./counter.mjs" for web implements {
  tick
  calls
}

let first = tick(label: 10)
let second = tick(label: 20)
export let unobserved: Int = tick(label: 30)

export function main(): Int {
  let before = calls(unused: 0)
  let repeated = second
  let observedSecond = first
  let repeatedAgain = first
  return if (before == 3 && repeated == 2 && observedSecond == 1 && repeatedAgain == 1 && calls(unused: 0) == 3) {
    produce 0
  } else {
    produce 1
  }
}
