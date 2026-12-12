function apply(f: () => Int): Int {
  return f()
}

let early: Int = apply(f: () => later)

let later: Int = 1

export function main(): Int {
  return early
}
