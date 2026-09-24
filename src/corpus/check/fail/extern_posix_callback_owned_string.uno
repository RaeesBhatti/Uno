import "uno:string"

function consume(text: String): CInt {
  return text |> string.length |> CInt
}

extern "<host_callbacks.h>" for posix {
  type int as CInt(value: Int)
  function type "int (*)(const char *)" as StringCallback {
    call as invokeString(fn: StringCallback, text: *String): CInt
  }
  callback StringCallback as stringCallback implements consume
}
