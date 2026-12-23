// uno:json — compile reusable schemas into first-class JSON codecs.

import "uno:codec" as codecLib
import { type Codec } from "uno:codec"
import { type Schema } from "uno:schema"
import "uno:internal/json_kernel" as kernel

/// Interpret a structural schema as a UTF-8 JSON text codec.
export function codec<T>(using: Schema<T>): Codec<String, T> {
  return codecLib.make(
    decode: (input: String) => kernel.decode(input: input, using: using),
    encode: (value: T) => kernel.encode(value: value, using: using),
  )
}
