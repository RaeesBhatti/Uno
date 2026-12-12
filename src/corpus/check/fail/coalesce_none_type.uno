function score(n: Int): Int {
  return match None ?? n | true => 1 | false => 2
}

export function main(): Int {
  return score(n: 42)
}
