extern "<stdint.h>" for posix {
  type "int32_t" as HostI32(value: Int)
  type "uint64_t" as HostU64(value: Int)
  storage "struct mismatched_context" as =ContextStorage {
    layout {
      "code": HostI32,
    }
    zeroed as makeContext(): =ContextStorage
    set "code" as setCode(of: *ContextStorage, to: HostU64): void
    end as endContext(of: =ContextStorage): void
  }
}

function main(): Void {
  let =context = makeContext()
  setCode(of: *context, to: HostU64(value: 7))
  endContext(of: context)

  return void
}
