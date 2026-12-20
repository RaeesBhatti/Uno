extern "<string.h>" for posix {
  type "size_t" as HostSize(value: Int)
  type char as HostChar(value: Int)
  mutable view "char *" as CharView {
    get value as readChar(of: CharView): HostChar
  }
  function memcpy as copyText(destination: CharView, source: *String, length: HostSize): CharView
}

function copyInto(destination: CharView, text: String): Int {
  let copied = copyText(destination, source: *text, length: HostSize(value: 1))
  return readChar(of: copied).value
}
