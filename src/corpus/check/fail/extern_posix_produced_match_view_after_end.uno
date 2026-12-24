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

function pick(flag: Switch, fallback: I64View): Int {
  let =cell = makeI64()
  let chosen = match Some(i64Address(of: *cell)) {
    Some(found) => {
      if (flag == On) {
        produce found
      }

      produce fallback
    },
    None => fallback,
  }
  endI64(of: cell)

  return readI64(of: chosen).value
}

function main(): Int {
  return 0
}
