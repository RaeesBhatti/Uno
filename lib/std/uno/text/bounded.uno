// uno:text/bounded -- format-neutral, bounded UTF-8 construction in Uno.

import "uno:text/builder" as textBuilder
import {
  type =Builder,
  Appended,
  LimitExceeded,
} from "uno:text/builder"

/// The sole owner of one bounded text construction.
export type =BoundedBuilder = BoundedBuilder(private builder: =Builder)
export type BoundedTextError = | OutputLimitExceeded | InvalidUtf8

let maximumBytes: Int = 67108864

/// Start a text of at most `maxBytes`. The limit is clamped to 0 through 64 MiB.
export function create(maxBytes: Int): =BoundedBuilder {
  return BoundedBuilder(builder: textBuilder.create(
    maximumBytes: maxBytes > maximumBytes ? maximumBytes : maxBytes,
    firstAllocationBytes: 64,
  ))
}

export function appendByte(
  builder: =BoundedBuilder,
  byte: U8,
): Result<=BoundedBuilder, BoundedTextError> {
  let BoundedBuilder(=inner) = builder
  return match textBuilder.appendByte(builder: inner, byte: byte) {
    Appended(=next) => Ok(BoundedBuilder(builder: next)),
    LimitExceeded(=owner) => {
      textBuilder.discard(builder: owner)
      produce Err(OutputLimitExceeded)
    },
  }
}

export function appendSlice(
  builder: =BoundedBuilder,
  source: String,
  from: Int,
  to: Int,
): Result<=BoundedBuilder, BoundedTextError> {
  let BoundedBuilder(=inner) = builder
  return match textBuilder.appendSlice(
    builder: inner,
    source: source,
    from: from,
    to: to,
  ) {
    Appended(=next) => Ok(BoundedBuilder(builder: next)),
    LimitExceeded(=owner) => {
      textBuilder.discard(builder: owner)
      produce Err(OutputLimitExceeded)
    },
  }
}

/// Bytes appended one at a time are `InvalidUtf8` unless they form UTF-8 text.
export function finish(builder: =BoundedBuilder): Result<String, BoundedTextError> {
  let BoundedBuilder(=inner) = builder
  return match textBuilder.finish(builder: inner) {
    Ok(text) => Ok(text),
    Err(_) => Err(InvalidUtf8),
  }
}
