function classify(carriage: String): Int {
  return match carriage { "\u{D}" => 0, _ => 1 }
}
export function main(): Int {
  let carriage = "\u{D}"
  if (classify(carriage: carriage) != 0) { panic("carriage return changed") }
  return 0
}
