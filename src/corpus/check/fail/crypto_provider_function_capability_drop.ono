extern "<dlfcn.h>" for posix {
  type "void *" as DynamicSymbol
  function type "void *(*)(void)" as =ProviderFunction {
    symbol as providerFunction(of: DynamicSymbol): =ProviderFunction
    call as invokeProviderFunction(fn: *=ProviderFunction): DynamicSymbol
    end as endProviderFunction(fn: =ProviderFunction): void
  }
  constant "NULL" as nullSymbol: DynamicSymbol
}

function main(): Int {
  let =providerFn = providerFunction(of: nullSymbol)
  return 0
}
