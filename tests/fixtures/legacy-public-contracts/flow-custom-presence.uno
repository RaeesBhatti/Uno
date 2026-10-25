export type Slot = Empty | Full(Int)
export function toBool(of: Slot): Bool {
  return match of { Empty => false, Full(_) => true }
}
export function payload(value: Slot): Int {
  if (value) { return value }
  return 0
}
export function main(): Int {
  if (payload(value: Full(7)) != 7 || payload(value: Empty) != 0) { panic("custom presence narrowing changed") }
  return 0
}
