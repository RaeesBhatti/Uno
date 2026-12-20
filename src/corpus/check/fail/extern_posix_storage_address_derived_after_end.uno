extern "<stdint.h>" for posix {
  type "size_t" as HostSize(value: Int)
  type char as HostChar(value: Int)
  type "void *" as VoidPointer
  mutable view "char *" as CharView {
    interpret as charView(of: VoidPointer): CharView
    get value as readChar(of: CharView): HostChar
    set value as writeChar(of: CharView, to: HostChar): void
    offset as charOffset(of: CharView, by: HostSize): CharView
  }
  storage char array as =CharStorage {
    zeroed as makeChars(capacity: Int): =CharStorage
    address as charsPointer(of: *CharStorage): VoidPointer
    end as endChars(of: =CharStorage): void
  }
}

function main(): Int {
  let =arena = makeChars(capacity: 8)
  let pointer = charsPointer(of: *arena)
  let base = charView(of: pointer)
  let second = charOffset(of: base, by: HostSize(value: 1))
  endChars(of: arena)
  writeChar(of: second, to: HostChar(value: 1))

  return 0
}
