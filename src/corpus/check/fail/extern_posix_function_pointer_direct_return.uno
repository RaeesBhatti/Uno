extern "<host_callbacks.h>" for posix {
  type int as CInt(value: Int)
  function type "int (*)(int)" as UnaryCallback {
    call as invokeUnary(fn: UnaryCallback, value: CInt): CInt
  }
  function "host_callback" as hostCallback(): UnaryCallback
}
