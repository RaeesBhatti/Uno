export function payload(value: Option<Int>): Int {
  return match value { Some(amount) | None => 0 }
}
