import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"

function reflect(value: CInt): CInt {
  return value
}

extern "./extern_function_pointer_callback_host.h" for posix {
  type "void *" as DynamicSymbol
  type "int" as CInt(value: Int)
  type "size_t" as HostSize(value: Int)

  function type "uno_test_unary_function" as =DynamicUnary {
    symbol as dynamicUnary(of: DynamicSymbol): =DynamicUnary
    call as callDynamicUnary(
      fn: *=DynamicUnary,
      value: CInt,
    ): CInt
    end as endDynamicUnary(fn: =DynamicUnary): void
  }

  function type "uno_test_unary_function" as StaticUnary {
    call as callStaticUnary(
      fn: StaticUnary,
      value: CInt,
    ): CInt
  }

  function type "uno_test_buffer_function" as =DynamicBuffer {
    symbol as dynamicBuffer(of: DynamicSymbol): =DynamicBuffer
    call as callDynamicBuffer(
      fn: *=DynamicBuffer,
      contents: *Bytes,
      length: HostSize,
    ): CInt
    end as endDynamicBuffer(fn: =DynamicBuffer): void
  }

  callback StaticUnary as reflectedUnary implements reflect

  function "uno_test_unary_symbol" as unarySymbol(): DynamicSymbol
  function "uno_test_buffer_symbol" as bufferSymbol(): DynamicSymbol
  function "uno_test_invoke_callback" as invokeCallback(
    callback: StaticUnary,
    value: CInt,
  ): CInt
}

export function main(): Int {
  let =dynamic = dynamicUnary(of: unarySymbol())
  let indirect = callDynamicUnary(
    fn: *dynamic,
    value: CInt(value: 21),
  )
  endDynamicUnary(fn: dynamic)
  let =bufferFunction = dynamicBuffer(of: bufferSymbol())
  let contents = bytes.fromUtf8(of: "abc")
  let buffer = callDynamicBuffer(
    fn: *bufferFunction,
    contents: *contents,
    length: HostSize(value: bytes.length(of: contents)),
  )
  endDynamicBuffer(fn: bufferFunction)
  let callback = invokeCallback(
    callback: reflectedUnary,
    value: CInt(value: 37),
  )
  if (indirect.value == 42 && buffer.value == 43 && callback.value == 37) {
    return 0
  }
  return 1
}
