// Individual bytes are permitted, but finishing invalid UTF-8 reports an error
// rather than manufacturing a Uno String.
import "uno:text/bounded" as boundedText
import { InvalidUtf8 } from "uno:text/bounded"

export function main(): Int {
  let =start = boundedText.create(maxBytes: 1)
  return match boundedText.appendByte(builder: start, byte: 255) {
    Ok(=builder) => {
      produce boundedText.finish(builder: builder) == Err(InvalidUtf8) ? 42 : 2
    },
    Err(_) => 1,
  }
}
