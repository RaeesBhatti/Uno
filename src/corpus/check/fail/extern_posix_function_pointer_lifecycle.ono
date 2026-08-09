extern "<dlfcn.h>" for posix {
  type int as CInt(value: Int)
  function type "int (*)(int)" as =UnaryFunction {
    call as invokeUnary(fn: *=UnaryFunction, value: CInt): CInt
  }
}
