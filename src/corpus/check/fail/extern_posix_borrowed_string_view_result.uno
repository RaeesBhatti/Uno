extern "<string.h>" for posix {
  type int as CInt(value: Int)
  type char as HostChar(value: Int)
  mutable view "char *" as CharView {
    get value as readChar(of: CharView): HostChar
    set value as writeChar(of: CharView, to: HostChar): void
  }
  function strchr as strchr(text: *String, ch: CInt): CharView
}

function main(text: String): Int {
  let found = strchr(text: *text, ch: CInt(value: 97))
  writeChar(of: found, to: HostChar(value: 98))

  return 0
}
