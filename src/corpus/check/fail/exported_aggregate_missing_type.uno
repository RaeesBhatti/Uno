// E0311: aggregate exports cannot publish an inferred interface either.
type Packet = Packet(value: Int)
export let packet = Packet(value: 7)
