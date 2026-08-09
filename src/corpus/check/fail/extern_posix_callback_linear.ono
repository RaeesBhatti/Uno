function reflect(value: CInt): CInt {
  return value
}

extern "<dlfcn.h>" for posix {
  type "void *" as DynamicSymbol
  type int as CInt(value: Int)
  function type "int (*)(int)" as =UnaryFunction {
    symbol as unarySymbol(of: DynamicSymbol): =UnaryFunction
    call as invokeUnary(fn: *=UnaryFunction, value: CInt): CInt
    end as endUnary(fn: =UnaryFunction): void
  }
  callback UnaryFunction as unaryCallback implements reflect
}
