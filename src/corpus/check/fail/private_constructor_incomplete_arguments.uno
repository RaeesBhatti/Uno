// E0311: a private constructor's bare List type would erase its element type.
type Packet = Packet(values: List)
export function wrong(seed: Int): List<String> {
  seed
  let packet = Packet(values: [7])
  return packet.values
}
