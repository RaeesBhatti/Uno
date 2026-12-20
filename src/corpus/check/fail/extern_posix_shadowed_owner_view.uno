extern "<stdint.h>" for posix {
  type "int64_t" as HostI64(value: Int)
  mutable view "int64_t *" as I64View {
    get value as readI64(of: I64View): HostI64
    set value as writeI64(of: I64View, to: HostI64): void
  }
  storage "int64_t" as =I64Storage {
    zeroed as makeI64(): =I64Storage
    address as i64Address(of: *I64Storage): I64View
    end as endI64(of: =I64Storage): void
  }
}

function main(): Int {
  let =cell = makeI64()
  let v = i64Address(of: *cell)
  endI64(of: cell)
  let result = {
    let =cell = makeI64()
    writeI64(of: v, to: HostI64(value: 1))
    endI64(of: cell)
    produce 0
  }
  return result
}
