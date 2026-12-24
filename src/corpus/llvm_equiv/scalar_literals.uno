import "uno:float"

export function main(): Int {
  let answer = 42
  let enabled = true
  let fraction = 1e-6
  let finished = void
  finished
  let shown = inspect(enabled) + " " + inspect(finished)

  return float.toString(of: fraction) == "0.000001" && shown == "true void" ? answer : 0
}
