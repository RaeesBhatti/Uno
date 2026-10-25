// E0011: even a private constructor cannot declare an empty type.
type Packet = Packet(value: ())
export function wrong(seed: Int): String {
  seed
  let packet = Packet(value: 7)
  return packet.value
}
