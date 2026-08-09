extern "<stdint.h>" for posix {
  type "int32_t" as HostI32(value: Int)
  storage "struct duplicate_context" as =ContextStorage {
    layout {
      "code": HostI32,
      "code": HostI32,
    }
    zeroed as makeContext(): =ContextStorage
    end as endContext(of: =ContextStorage): void
  }
}

function main(): Void {
  let =context = makeContext()
  endContext(of: context)

  return void
}
