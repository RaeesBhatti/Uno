extern "<host_borrow.h>" for posix {
  type int as =Descriptor
  type "size_t" as HostSize(value: Int)
  type char as HostChar(value: Int)
  type "int64_t" as HostI64(value: Int)
  type "void *" as VoidPointer
  mutable view "char *" as CharView {
    interpret as charView(of: VoidPointer): CharView
    get value as readChar(of: CharView): HostChar
    set value as writeChar(of: CharView, to: HostChar): void
    offset as charOffset(of: CharView, by: HostSize): CharView
  }
  mutable view "int64_t *" as I64View {
    get value as readI64(of: I64View): HostI64
    set value as writeI64(of: I64View, to: HostI64): void
  }
  storage char array as =CharStorage {
    zeroed as makeChars(capacity: Int): =CharStorage
    address as charsPointer(of: *CharStorage): VoidPointer
    end as endChars(of: =CharStorage): void
  }
  storage "int64_t" as =I64Storage {
    zeroed as makeI64(): =I64Storage
    address as i64Address(of: *I64Storage): I64View
    end as endI64(of: =I64Storage): void
  }
  function "host_open" as open(): =Descriptor
  function "host_observe" as observe(descriptor: *=Descriptor): Int
  function "host_close" as close(descriptor: =Descriptor): Int
}

type =Owned =
  | Owned(cell: =I64Storage, chars: =CharStorage)

function observeThenClose(): Int {
  let =descriptor = open()
  let observed = observe(descriptor: *descriptor)
  let closed = close(descriptor)

  return observed == closed ? 1 : 0
}

function second(base: CharView): CharView {
  return charOffset(of: base, by: HostSize(value: 1))
}

function readThenEnd(): Int {
  let =cell = makeI64()
  let view = i64Address(of: *cell)
  writeI64(of: view, to: HostI64(value: 7))
  let read = readI64(of: view)
  endI64(of: cell)

  return read.value
}

function movedOwner(): Int {
  let =cell = makeI64()
  let =chars = makeChars(capacity: 4)
  let view = i64Address(of: *cell)
  let text = second(base: charView(of: charsPointer(of: *chars)))
  let =owned = Owned(cell, chars)
  writeI64(of: view, to: HostI64(value: 1))
  writeChar(of: text, to: HostChar(value: 65))
  let Owned(=movedCell, =movedChars) = owned
  let read = readI64(of: i64Address(of: *movedCell))
  endChars(of: movedChars)
  endI64(of: movedCell)

  return read.value
}

function main(): Int {
  let total = readThenEnd()
  return total == movedOwner() ? observeThenClose() : 0
}
