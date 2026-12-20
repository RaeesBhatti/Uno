extern "<host.h>" for posix {
  type int as CInt(value: Int)
  type "int (*)(int)" as RawFn
  constant "NULL" as nullFn: RawFn
  function "host_call" as callRaw(fn: *RawFn): CInt
}

function main(): Int {
  let f = nullFn
  return callRaw(fn: *f atBytes 1).value
}
