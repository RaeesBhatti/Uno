// Collector regression: source JSON parsing and bounded text construction must
// release temporary state while managed values remain rooted between elements.
import "uno:json_value" as json
import "uno:text/bounded" as boundedText
import { type =BoundedBuilder } from "uno:text/bounded"
import "uno:int"
import "uno:string"
import "posix:env" as env
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let source = match env.args(unused: 0) {
    Ok([_, provided]) => provided,
    _ => try jsonArray(index: 0, remaining: 300),
  }
  return Ok(match json.parse(source: source) {
    Err(_) => 2,
    Ok(value) => match json.stringify(value: value) {
      Err(_) => 3,
      Ok(encoded) => if (encoded == source) { produce 0 } else { produce 4 },
    },
  })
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

function jsonArray(index: Int, remaining: Int): Result<String, TestFailure> {
  let =start = boundedText.create(maxBytes: 65536)
  return jsonArrayGo(
    index: index,
    remaining: remaining,
    builder: try append(builder: start, text: "["),
  )
}

function append(builder: =BoundedBuilder, text: String): Result<=BoundedBuilder, TestFailure> {
  return Ok(match boundedText.appendSlice(
    builder: builder,
    source: text,
    from: 0,
    to: string.utf8ByteLength(of: text),
  ) {
    Ok(=next) => next,
    Err(_) => try Err(TestFailure(message: "gc workspace fixture output bound exceeded")),
  })
}

function jsonArrayGo(
  index: Int,
  remaining: Int,
  builder: =BoundedBuilder,
): Result<String, TestFailure> {
  if (remaining == 0) {
    return match boundedText.finish(builder: try append(builder: builder, text: "]")) {
      Ok(text) => Ok(text),
      Err(_) => Err(TestFailure(message: "gc workspace fixture is not UTF-8")),
    }
  }
  let separator = if (index == 0) { produce "" } else { produce "," }
  let entry = "\"" + int.toString(of: index)
    + "-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\""
  let nextIndex = match index + 1 {
    Ok(value) => value,
    Err(_) => index,
  }
  let nextRemaining = match remaining - 1 {
    Ok(value) => value,
    Err(_) => remaining,
  }
  let =withSeparator = try append(builder: builder, text: separator)
  let =withEntry = try append(builder: withSeparator, text: entry)
  return jsonArrayGo(
    index: nextIndex,
    remaining: nextRemaining,
    builder: withEntry,
  )
}
