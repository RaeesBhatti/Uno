import { type Bytes } from "uno:bytes"

extern "<dlfcn.h>" for posix {
  type "void *" as DynamicSymbol
  type int as CInt(value: Int)
  type "size_t" as HostSize(value: Int)
  function type "int (*)(const void *, size_t)" as =BufferFunction {
    symbol as bufferSymbol(of: DynamicSymbol): =BufferFunction
    call as invokeBuffer(fn: *=BufferFunction, bytes: Bytes, length: HostSize): CInt
    end as endBuffer(fn: =BufferFunction): void
  }
}
