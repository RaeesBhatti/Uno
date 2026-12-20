extern "<stdint.h>" for posix {
  type char as HostChar(value: Int)
  mutable view "char *" as CharView {
    set value as writeChar(of: CharView, to: HostChar): void
  }
}

extern "<string.h>" for posix {
  type int as CInt(value: Int)
  function strchr as strchr(text: *String, ch: CInt): CharView
}

function main(text: String): Int {
  writeChar(of: strchr(text: *text, ch: CInt(value: 97)), to: HostChar(value: 98))
  return 0
}
