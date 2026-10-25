export type Inner = Inner(value: Int)
export type Packet = Packet(inner: Inner, count: Int)
export function packet(): Packet {
  return Packet(inner: Inner(value: 1), count: 2)
}
export function main(): Int {
  let value = packet()
  if (value.inner.value != 1 || value.count != 2) { panic("record field values changed") }
  return 0
}
