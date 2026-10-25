// uno:codec — first-class bidirectional mappings between wire values and Uno values.

import { type DecodeError, type EncodeError } from "uno:core"

/// An executable bidirectional mapping between `Wire` and `Value`.
/// The two functions are stored together so their wire/value types cannot drift.
export type Codec<Wire, Value> = Codec(
  private decoder: (input: Wire) => Result<Value, DecodeError>,
  private encoder: (value: Value) => Result<Wire, EncodeError>,
)

/// Construct a codec from a complete decoder/encoder pair.
export function make<Wire, Value>(
  decode: (input: Wire) => Result<Value, DecodeError>,
  encode: (value: Value) => Result<Wire, EncodeError>,
): Codec<Wire, Value> {
  return Codec(decoder: decode, encoder: encode)
}

export function decode<Wire, Value>(
  input: Wire,
  using: Codec<Wire, Value>,
): Result<Value, DecodeError> {
  let Codec(decoder, _) = using
  return decoder(input: input)
}

export function encode<Wire, Value>(
  value: Value,
  using: Codec<Wire, Value>,
): Result<Wire, EncodeError> {
  let Codec(_, encoder) = using
  return encoder(value: value)
}
