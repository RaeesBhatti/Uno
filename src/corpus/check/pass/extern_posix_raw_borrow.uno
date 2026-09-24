extern "./host.h" for posix {
  type "size_t" as Size(value: Int)
  type "void *" as Pointer
  constant "NULL" as nullPointer: Pointer
  variable errno as hostErrno: Int
  function "host_read" as read(destination: *Pointer, capacity: Size): Size
}

function main(): Int {
  let pointer = nullPointer
  let capacity = Size(value: 1)
  let result = read(destination: *pointer, capacity)
  let error = hostErrno
  if (pointer == nullPointer && error == 0) {
    return result.value
  }

  return error
}
