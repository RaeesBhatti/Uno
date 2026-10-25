// E0011: a positional constructor cannot declare bare () as a nested type.
export type Packet = | EmptyPacket | Packet(List<Option<()>>)
