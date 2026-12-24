import "uno:string" as string
import "uno:text/builder" as textBuilder
import {
  type =Builder,
  Appended,
  LimitExceeded,
} from "uno:text/builder"
import "uno:log"

type TestFailure = TestFailure(message: String)

let block64: String = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"

let block128: String = block64 + block64

let block256: String = block128 + block128

let block512: String = block256 + block256

let block1024: String = block512 + block512

let block2048: String = block1024 + block1024

let block4096: String = block2048 + block2048

function fill(builder: =Builder, remaining: Int): Result<=Builder, TestFailure> {
  if (remaining == 0) {
    return Ok(builder)
  }

  let =next = match textBuilder.appendSlice(builder, source: block4096, from: 0, to: 4096) {
    Appended(=ready) => ready,
    LimitExceeded(=atLimit) => {
      textBuilder.discard(builder: atLimit)
      produce try Err(TestFailure(message: "unexpected builder limit"))
    },
  }
  return fill(
    builder: next,
    remaining: match remaining - 1 | Ok(value) => value | Err(_) => remaining,
  )
}

function checks(): Result<Int, TestFailure> {
  let output = textBuilder.finish(
    builder: try fill(
      builder: textBuilder.create(maximumBytes: 2097152, firstAllocationBytes: 64),
      remaining: 512,
    ),
  )
  return Ok(match output { Ok(text) => string.utf8ByteLength(of: text) == 2097152 ? 42 : 1, Err(_) => 1 })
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
