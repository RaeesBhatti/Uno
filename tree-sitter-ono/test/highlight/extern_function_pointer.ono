function reflect(value: CInt): CInt {
//       ^^^^^^^ function
  return value
}

extern "<host.h>" for posix {
  function type "int (*)(int)" as =DynamicFn {
  // <- keyword.function
  //       ^^^^ keyword.function
    symbol as dynamicFn(of: DynamicSymbol): =DynamicFn
    // <- keyword
    //        ^^^^^^^^^ function
    call as invoke(function: *=DynamicFn, value: CInt): CInt
    // <- keyword
    end as endDynamicFn(function: =DynamicFn): void
  }

  callback CallbackFn as callbackFn implements reflect
  // <- keyword
  //       ^^^^^^^^^^ type
  //                     ^^^^^^^^^^ constant
  //                                                     ^^^^^^^ function

  storage "struct task" as =Task {
    address as taskAddress(of: *Task): DynamicSymbol
    // <- keyword
    //         ^^^^^^^^^^^ function
  }
}
