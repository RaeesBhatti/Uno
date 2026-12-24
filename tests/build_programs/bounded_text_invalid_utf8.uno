// Individual bytes are permitted, but finishing invalid UTF-8 is an invariant
// violation rather than manufacturing a Uno String.
import "uno:text/bounded" as boundedText

export function main(): Int {
  let =start = boundedText.create(maxBytes: 1)
  return match boundedText.appendByte(builder: start, byte: 255) {
    Ok(=builder) => {
      produce boundedText.finish(builder: builder) == "" ? 1 : 2
    },
    Err(_) => 1,
  }
}
