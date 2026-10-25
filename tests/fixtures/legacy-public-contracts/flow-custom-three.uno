export type Slot = Empty | Full(Int) | Partial(Int)
export function toBool(of: Slot): Bool {
  return match of { Empty => false, Full(_) => true, Partial(_) => true }
}
export function payload(value: Slot): Int {
  if (value) { return value }
  return 0
}
