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

type Switch =
  | On
  | Off

function main(flag: Switch): Int {
  let =cell = makeI64()
  let view = i64Address(of: *cell)
  let picked = if (flag == On) {
    endI64(of: cell)
    let =cell = makeI64()

    produce 1
  } else {
    produce 0
  }
  writeI64(of: view, to: HostI64(value: picked))
  endI64(of: cell)

  return picked
}
