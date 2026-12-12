let early: String = readLate(seed: "a")

function readLate(seed: String): String {
  return seed + late
}

let late: String = "x"

export function main(): Int {
  return early == "ax" ? 0 : 1
}
