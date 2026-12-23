import "uno:string" as string
import "uno:text/builder" as textBuilder
import {
  type =AppendResult,
  type =Builder,
  Appended,
  LimitExceeded,
} from "uno:text/builder"

function ready(step: =AppendResult): =Builder {
  return match step {
    Appended(=builder) => builder,
    LimitExceeded(=builder) => {
      textBuilder.discard(builder)
      produce panic("unexpected text builder limit")
    },
  }
}

export function main(): Int {
  let =first = ready(
    step: textBuilder.appendSlice(
      builder: textBuilder.create(maximumBytes: 16, firstAllocationBytes: 2),
      source: "ac",
      from: 0,
      to: 2,
    ),
  )
  let =second = ready(step: textBuilder.insert(builder: first, at: 1, text: "b"))
  let =third = ready(step: textBuilder.appendByte(builder: second, byte: 240))
  let =fourth = ready(step: textBuilder.appendByte(builder: third, byte: 159))
  let =fifth = ready(step: textBuilder.appendByte(builder: fourth, byte: 152))
  let =sixth = ready(step: textBuilder.appendByte(builder: fifth, byte: 128))
  let output = textBuilder.finish(builder: sixth)
  let recovered = match textBuilder.appendSlice(
    builder: textBuilder.create(maximumBytes: 3, firstAllocationBytes: 64),
    source: "four",
    from: 0,
    to: 4,
  ) {
    Appended(=unexpected) => {
      let _ = textBuilder.finish(builder: unexpected)
      produce false
    },
    LimitExceeded(=atLimit) => match textBuilder.appendSlice(
      builder: atLimit,
      source: "fit",
      from: 0,
      to: 3,
    ) {
      Appended(=complete) => textBuilder.finish(builder: complete) == "fit",
      LimitExceeded(=unexpected) => {
        textBuilder.discard(builder: unexpected)
        produce false
      },
    },
  }

  return output == "abc😀" && string.utf8ByteLength(of: output) == 7 && recovered ? 42 : 1
}
