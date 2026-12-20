extern "<string.h>" for posix {
  type int as CInt(value: Int)
  type "void *" as Symbol
  type char as HostChar(value: Int)
  mutable view "char *" as CharView {
    set value as writeChar(of: CharView, to: HostChar): void
  }
  function type "char *(*)(const char *, int)" as =StrchrFn {
    symbol as strchrFn(of: Symbol): =StrchrFn
    call as callStrchr(fn: *=StrchrFn, text: *String, ch: CInt): CharView
    end as endStrchr(fn: =StrchrFn): void
  }
}

function main(): Int {
  return 0
}
