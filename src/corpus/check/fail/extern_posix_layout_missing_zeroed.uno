extern "<stdint.h>" for posix {
  type "int32_t" as HostI32(value: Int)
  storage "struct uninitialized_context" as =ContextStorage {
    layout {
      "code": HostI32,
    }
    end as endContext(of: =ContextStorage): void
  }
}

function main(): Void {
  return void
}
