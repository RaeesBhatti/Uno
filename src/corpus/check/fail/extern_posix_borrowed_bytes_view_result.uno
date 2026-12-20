import { type Bytes } from "uno:bytes"

extern "<string.h>" for posix {
  type int as CInt(value: Int)
  type "size_t" as HostSize(value: Int)
  type "unsigned char" as HostByte(value: Int)
  view "unsigned char *" as ByteView {
    get value as readByte(of: ByteView): HostByte
  }
  function memchr as memchr(data: *Bytes, ch: CInt, count: HostSize): ByteView
}

function main(data: Bytes): Int {
  let found = memchr(data: *data, ch: CInt(value: 97), count: HostSize(value: 1))
  return readByte(of: found).value
}
