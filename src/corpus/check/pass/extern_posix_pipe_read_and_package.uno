extern "<stdint.h>" for posix {
  type "int64_t" as HostI64(value: Int)
  mutable view "int64_t *" as I64View {
    get value as readI64(of: I64View): HostI64
    set value as writeI64(of: I64View, to: HostI64): void
  }
  mutable view "int64_t **" as SlotView {
    get value as loadSlot(of: SlotView): I64View
  }
  storage "int64_t" as =I64Storage {
    zeroed as makeI64(): =I64Storage
    address as i64Address(of: *I64Storage): I64View
    end as endI64(of: =I64Storage): void
  }
  storage "int64_t *" as =SlotStorage {
    zeroed as makeSlot(): =SlotStorage
    address as slotAddress(of: *SlotStorage): SlotView
    end as endSlot(of: =SlotStorage): void
  }
}

type =Held =
  | Held(cell: =I64Storage, n: Int)

function loaded(): Int {
  let =slot = makeSlot()
  let stored = slotAddress(of: *slot) |> loadSlot()
  endSlot(of: slot)

  return readI64(of: stored).value
}

function packaged(): Int {
  let =cell = makeI64()
  let view = i64Address(of: *cell)
  let =held = cell |> Held(n: 1)
  writeI64(of: view, to: HostI64(value: 1))
  let Held(=inner, n) = held
  endI64(of: inner)

  return n
}

function main(): Int {
  return loaded() == packaged() ? 0 : 1
}
