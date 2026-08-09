function wrong(value: CInt): void {
  if (value.value == 0) {
    return void
  }

  return void
}

extern "<host_callbacks.h>" for posix {
  type int as CInt(value: Int)
  function type "int (*)(int)" as UnaryCallback {
    call as invokeUnary(fn: UnaryCallback, value: CInt): CInt
  }
  callback UnaryCallback as unaryCallback implements wrong
}
