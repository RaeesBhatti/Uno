import "file:./effects.uno" as effects

let fourth = effects.tick(label: 40)
let observed = effects.unobserved

export function main(): Int {
  return if (fourth == 4 && observed == 3 && effects.calls(unused: 0) == 4) {
    produce 0
  } else {
    produce 1
  }
}
