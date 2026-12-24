import "uno:text/builder" as textBuilder
import { Appended, LimitExceeded } from "uno:text/builder"

export function main(): Int {
  let =builder = match textBuilder.appendByte(
    builder: textBuilder.create(maximumBytes: 1, firstAllocationBytes: 2),
    byte: 255,
  ) {
    Appended(=ready) => ready,
    LimitExceeded(=atLimit) => {
      textBuilder.discard(builder: atLimit)
      produce panic("unexpected builder limit")
    },
  }
  return textBuilder.finish(builder) == "" ? 1 : 2
}
