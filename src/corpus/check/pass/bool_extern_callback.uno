// C fixes the parameter types of a function it calls back.
extern "./flag.h" for posix {
  type "int" as CInt(value: Int)
  function type "flag_function" as FlagFunction {
    call as callFlag(fn: FlagFunction, flag: Bool): CInt
  }
  callback FlagFunction as flagCallback implements observe
  function "invoke_flag" as invokeFlag(callback: FlagFunction): CInt
}

function observe(flag: Bool): CInt {
  return CInt(value: flag ? 7 : 3)
}

export function main(): Int {
  return invokeFlag(callback: flagCallback).value
}
