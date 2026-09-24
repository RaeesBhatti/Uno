import "uno:string" as string
import "uno:text_builder" as textBuilder
import {
  type =Builder,
  Appended,
  LimitExceeded,
} from "uno:text_builder"

let block64: String = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"

let block128: String = block64 + block64

let block256: String = block128 + block128

let block512: String = block256 + block256

let block1024: String = block512 + block512

let block2048: String = block1024 + block1024

let block4096: String = block2048 + block2048

function fill(builder: =Builder, remaining: Int): =Builder {
  if (remaining == 0) {
    return builder
  }

  let =next = match textBuilder.appendSlice(builder, source: block4096, from: 0, to: 4096) {
    Appended(=ready) => ready,
    LimitExceeded(=atLimit) => {
      textBuilder.discard(builder: atLimit)
      produce panic("unexpected builder limit")
    },
  }
  return fill(
    builder: next,
    remaining: match remaining - 1 | Ok(value) => value | Err(_) => panic("pressure fixture counter underflow"),
  )
}

export function main(): Int {
  let output = textBuilder.finish(
    builder: fill(
      builder: textBuilder.create(maximumBytes: 2097152, firstAllocationBytes: 64),
      remaining: 512,
    ),
  )
  return string.utf8ByteLength(of: output) == 2097152 ? 42 : 1
}
