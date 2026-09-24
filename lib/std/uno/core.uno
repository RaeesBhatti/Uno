// uno:core — shared types used across the portable standard library.

/// Out-of-range failure for conversions and bounds checks.
export type OutOfRange = | OutOfRange

/// Three-way comparison result (replaces sentinel `-1` / `0` / `1` ints).
export type Ordering =
  | Less
  | Equal
  | Greater

/// Structured decode failure. `path` identifies the rejected wire location and
/// `message` explains the violated schema invariant. Kept in core so format
/// codecs and schemas share one error type without a package cycle.
export type DecodeError = DecodeError(path: String, message: String)

/// Failure while validating or serializing a Uno value through a schema.
export type EncodeError = EncodeError(path: String, message: String)

/// Construct a decode failure outside this module without relying on an
/// imported union-constructor symbol at the native ABI boundary.
export function makeDecodeError(path: String, message: String): DecodeError {
  return DecodeError(path: path, message: message)
}

/// Keep or drop an element in `list.filter` (not `Option` — filter must not map).
export type Filter =
  | Keep
  | Drop

/// Failure of numeric `+ - * / %` and unary `-` (R-ARITH-RESULT).
/// Also ambient in every module (language-level, like `Result`).
export type ArithError =
  | Overflow
  | DivisionByZero
