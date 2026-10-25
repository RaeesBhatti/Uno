function choose(value: Int, inner: Int): Int {
  return match value { 0 => (match inner { 0 => 7, _ => 0 }), _ => 9 }
}
function nestedSubject(inner: Int): Int {
  return match (match inner { 0 => 7, _ => 0 }) { 0 => 0, _ => 8 }
}
export function main(): Int {
  if (choose(value: 0, inner: 1) != 0) { panic("nested arm changed") }
  if (choose(value: 1, inner: 1) != 9) { panic("outer arm changed") }
  if (nestedSubject(inner: 1) != 0) { panic("nested subject changed") }
  return 0
}
