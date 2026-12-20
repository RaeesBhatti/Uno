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

type Box<T> =
  | Box(value: T)

function measure(view: I64View): Box<Int> {
  return Box(value: readI64(of: view).value)
}

function main(): Int {
  let =cell = makeI64()
  let view = i64Address(of: *cell)
  let =cell2 = cell
  writeI64(of: view, to: HostI64(value: 1))
  let boxed = measure(view)
  endI64(of: cell2)
  let Box(value) = boxed

  return value
}
