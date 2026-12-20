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

type Wrap =
  | Wrap(v: I64View)

export function lt(left: Wrap, right: Wrap): Bool {
  return readI64(of: left.v).value < readI64(of: right.v).value
}

function finish(cell: =I64Storage, other: I64View): Wrap {
  endI64(of: cell)
  return Wrap(v: other)
}

function main(other: I64View): Int {
  let =cell = makeI64()
  let w = Wrap(v: i64Address(of: *cell))

  return w < finish(cell, other) ? 1 : 0
}
