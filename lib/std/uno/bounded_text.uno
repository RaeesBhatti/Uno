// uno:bounded_text -- format-neutral, bounded UTF-8 construction in Uno.

import "uno:text_builder" as textBuilder
import {
  type =Builder,
  Appended,
  LimitExceeded,
} from "uno:text_builder"

/// The sole owner of one bounded text construction.
export type =BoundedBuilder = BoundedBuilder(private builder: =Builder)
export type BoundedTextError = | OutputLimitExceeded

let maximumBytes: Int = 67108864

export function create(maxBytes: Int): =BoundedBuilder {
  if (maxBytes < 0 || maxBytes > maximumBytes) {
    return panic("bounded text limit must be between 0 and 64 MiB")
  }
  return BoundedBuilder(builder: textBuilder.create(
    maximumBytes: maxBytes,
    firstAllocationBytes: 64,
  ))
}

export function appendByte(
  builder: =BoundedBuilder,
  byte: Int,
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

export function finish(builder: =BoundedBuilder): String {
  let BoundedBuilder(=inner) = builder
  return textBuilder.finish(builder: inner)
}
