extern "<host.h>" for posix {
  type "void *" as Symbol
  type int as CInt(value: Int)
  function type "int (*)(int)" as =UnaryFn {
    symbol as unaryFn(of: Symbol): =UnaryFn
    call as callUnary(fn: *=UnaryFn, value: CInt): CInt
    end as endUnary(fn: =UnaryFn): void
  }
  constant "NULL" as nullSymbol: Symbol
}

function killAndZero(fn: =UnaryFn): CInt {
  endUnary(fn)
  return CInt(value: 0)
}

function main(): Int {
  let =fn = unaryFn(of: nullSymbol)
  let result = callUnary(fn: *fn, value: killAndZero(fn))

  return result.value
}
