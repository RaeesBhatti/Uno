extern "<host.h>" for posix {
  type "void *" as DynamicSymbol
  type int as CInt(value: Int)
  function type "int (*)(int)" as =DynamicFn {
    symbol as dynamicFn(of: DynamicSymbol): =DynamicFn
    call as invoke(fn: *=DynamicFn, value: CInt): CInt
    end as endDynamicFn(fn: =DynamicFn): void
  }
  constant "NULL" as nullSymbol: DynamicSymbol
}

function main(): Int {
  let =fn = dynamicFn(of: nullSymbol)
  let result = invoke(fn: *fn atBytes 4, value: CInt(value: 1))
  endDynamicFn(fn)

  return result.value
}
