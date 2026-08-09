extern "<stdint.h>" for posix {
  storage "struct managed_context" as =ContextStorage {
    layout {
      "text": String,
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
