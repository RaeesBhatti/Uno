function reflect(value: CInt): CInt {
  return value
}

extern "<host_callbacks.h>" for posix {
  type int as CInt(value: Int)
  function type "int (*)(int)" as UnaryCallback {
    call as invokeUnary(fn: UnaryCallback, value: CInt): CInt
  }
  callback UnaryCallback as unaryCallback implements reflect
  function "register_callback" as registerCallback(callback: UnaryCallback): CInt
}

function main(): Int {
  return registerCallback(callback: unaryCallback).value
}
