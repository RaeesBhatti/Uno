extern "./host.h" for posix {
  type "void *" as Pointer
  constant "NULL" as nullPointer: Pointer
  function "host_read" as read(destination: *Pointer): Int
}

function identity(value: Pointer): Pointer {
  return value
}

function main(): Int {
  return read(destination: *identity(value: nullPointer))
}
