let early: String = late + "!"

let late: String = "late"

export function main(): Int {
  return early == "late!" ? 0 : 1
}
