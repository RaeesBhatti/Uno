import "uno:string" as string
import "uno:text/builder" as textBuilder
import {
  type =AppendResult,
  type =Builder,
  Appended,
  LimitExceeded,
} from "uno:text/builder"
import "uno:log"

type TestFailure = TestFailure(message: String)

function ready(step: =AppendResult): Result<=Builder, TestFailure> {
  return Ok(match step {
    Appended(=builder) => builder,
    LimitExceeded(=builder) => {
      textBuilder.discard(builder)
      produce try Err(TestFailure(message: "unexpected text builder limit"))
    },
  })
}

function checks(): Result<Int, TestFailure> {
  let =first = try ready(
    step: textBuilder.appendSlice(
      builder: textBuilder.create(maximumBytes: 16, firstAllocationBytes: 2),
      source: "ac",
      from: 0,
      to: 2,
    ),
  )
  let =second = try ready(step: textBuilder.insert(builder: first, at: 1, text: "b"))
  let =third = try ready(step: textBuilder.appendByte(builder: second, byte: 240))
  let =fourth = try ready(step: textBuilder.appendByte(builder: third, byte: 159))
  let =fifth = try ready(step: textBuilder.appendByte(builder: fourth, byte: 152))
  let =sixth = try ready(step: textBuilder.appendByte(builder: fifth, byte: 128))
  let output = textBuilder.finish(builder: sixth)
  let recovered = match textBuilder.appendSlice(
    builder: textBuilder.create(maximumBytes: 3, firstAllocationBytes: 64),
    source: "four",
    from: 0,
    to: 4,
  ) {
    Appended(=unexpected) => {
      textBuilder.discard(builder: unexpected)
      produce false
    },
    LimitExceeded(=atLimit) => match textBuilder.appendSlice(
      builder: atLimit,
      source: "fit",
      from: 0,
      to: 3,
    ) {
      Appended(=complete) => textBuilder.finish(builder: complete) == Ok("fit"),
      LimitExceeded(=unexpected) => {
        textBuilder.discard(builder: unexpected)
        produce false
      },
    },
  }

  let length = match output { Ok(text) => string.utf8ByteLength(of: text), Err(_) => 0 }
  return Ok(output == Ok("abc😀") && length == 7 && recovered ? 42 : 1)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
