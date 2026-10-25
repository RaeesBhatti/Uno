export type Packet = | EmptyPacket | Packet(List<Option<Int>>)
export type Handler<T> = Handler(private value: T, transform: (value: T) => String)
export type Status = | Ready | Waiting
