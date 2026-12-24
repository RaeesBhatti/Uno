// E0423: a module-level `let _` runs at load and drops its value.
function count(from: Int): Int {
  return from
}

let _ = count(from: 1)

export function main(): Int {
  return 0
}
