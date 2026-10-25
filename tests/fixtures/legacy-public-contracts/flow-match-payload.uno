export function payload(value: Option<Int>): Int {
  return match value { Some(_) => value, None => 0 }
}
export function main(): Int {
  if (payload(value: Some(7)) != 7 || payload(value: None) != 0) { panic("match scrutinee payload changed") }
  return 0
}
