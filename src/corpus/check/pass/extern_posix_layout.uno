extern "<stdint.h>" for posix {
}

extern "<stddef.h>" for posix {
  type "int32_t" as HostI32(value: Int)
  type "void *" as HostPointer
  storage "struct fixture_context" as =ContextStorage {
    layout {
      "code": HostI32,
      "payload": HostPointer,
    }
    zeroed as makeContext(): =ContextStorage
    set "code" as setCode(of: *ContextStorage, to: HostI32): void
    set "payload" as setPayload(of: *ContextStorage, to: HostPointer): void
    end as endContext(of: =ContextStorage): void
  }
  constant "NULL" as nullPointer: HostPointer
}

function main(): Void {
  let =context = makeContext()
  setCode(of: *context, to: HostI32(value: 7))
  setPayload(of: *context, to: nullPointer)
  endContext(of: context)

  return void
}
