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

type Pair = Pair(view: I64View, count: Int)

function main(): Int {
  let =cell = makeI64()
  let Pair(view, count) = Pair(view: i64Address(of: *cell), count: 3)
  writeI64(of: view, to: HostI64(value: 1))
  let total = {
    let Pair(inner, n) = Pair(view: view, count: count)
    writeI64(of: inner, to: HostI64(value: 2))
    produce n
  }
  endI64(of: cell)
  return count == total ? total : 0
}
